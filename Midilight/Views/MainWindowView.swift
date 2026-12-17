import AppKit
import SwiftUI

/// Observes the hosting `NSWindow`'s fullscreen transitions and reports them to SwiftUI.
private struct WindowFullScreenObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            context.coordinator.attach(to: v.window)
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onChange = onChange
        DispatchQueue.main.async {
            context.coordinator.attach(to: nsView.window)
        }
    }

    @MainActor
    final class Coordinator {
        var onChange: (Bool) -> Void
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
        }

        deinit {
            for obs in observers { NotificationCenter.default.removeObserver(obs) }
        }

        func attach(to window: NSWindow?) {
            guard let window, window !== observedWindow else { return }
            for obs in observers { NotificationCenter.default.removeObserver(obs) }
            observers.removeAll()
            observedWindow = window

            let isCurrentlyFS = window.styleMask.contains(.fullScreen)
            onChange(isCurrentlyFS)

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onChange(true) }
            })
            observers.append(nc.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onChange(false) }
            })
        }
    }
}

/// Full-width dark-mode main window layout:
/// - Windowed Mode: Full-width Visualizer (optional/hideable) -> Transport Bar -> Collapsible Bottom Playlist
/// - Fullscreen Mode: 100% pure Visualizer; floating top + transport overlays appear only on mouse movement.
struct MainWindowView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var showFullScreenControls: Bool = false
    @State private var fullScreenHideTask: Task<Void, Never>?

    var body: some View {
        Group {
            if coordinator.isFullScreen {
                fullScreenLayout
            } else {
                windowedLayout
            }
        }
        .background(Color.black)
        .background(
            WindowFullScreenObserver { isFS in
                coordinator.isFullScreen = isFS
                if isFS {
                    if !coordinator.isVisualizerVisible {
                        coordinator.isVisualizerVisible = true
                        coordinator.visualizerRenderer?.setWindowOccluded(false)
                    }
                    revealFullScreenControlsTemporarily()
                } else {
                    fullScreenHideTask?.cancel()
                    showFullScreenControls = false
                }
            }
        )
        .preferredColorScheme(.dark)
        .sheet(isPresented: $coordinator.isPresetStudioPresented) {
            PresetStudioSheet(coordinator: coordinator)
        }
        .sheet(isPresented: $coordinator.isAboutPresented) {
            AboutLicensesView(
                pianos: coordinator.assetRegistry.pianos,
                catalog: coordinator.soundFontManager.catalogEntries
            )
        }
        .onKeyPress(phases: .down) { press in
            handleKeyPress(press)
        }
    }

    // MARK: - Fullscreen Pure-Visualizer Layout

    private var fullScreenLayout: some View {
        ZStack {
            VisualizerContainerView(coordinator: coordinator, showBuiltInTopBar: false)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                TopOverlayBar(coordinator: coordinator)
                Spacer()
                TransportBarView(coordinator: coordinator, isFloatingOverlay: true)
                    .frame(maxWidth: 880)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
            }
            .opacity(showFullScreenControls ? 1.0 : 0.0)
            .allowsHitTesting(showFullScreenControls)
            .animation(.easeInOut(duration: 0.25), value: showFullScreenControls)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealFullScreenControlsTemporarily()
            case .ended:
                scheduleFullScreenAutoHide()
            }
        }
    }

    // MARK: - Windowed Layout

    private var windowedLayout: some View {
        VSplitView {
            VStack(spacing: 0) {
                if coordinator.isVisualizerVisible {
                    VisualizerContainerView(coordinator: coordinator, showBuiltInTopBar: true)
                        .frame(minHeight: 280)
                } else {
                    // Compact preset bar when visualizer is hidden
                    TopOverlayBar(coordinator: coordinator)
                        .background(Color(nsColor: NSColor(calibratedWhite: 0.07, alpha: 1.0)))
                }

                Divider().opacity(0.35)

                TransportBarView(coordinator: coordinator)
            }
            .frame(maxWidth: .infinity, maxHeight: coordinator.isVisualizerVisible ? .infinity : nil)

            if coordinator.isPlaylistExpanded {
                PlaylistPaneView(coordinator: coordinator)
                    .frame(minHeight: 140, idealHeight: 220, maxHeight: coordinator.isVisualizerVisible ? 420 : .infinity)
            }
        }
        .frame(minWidth: 860, minHeight: coordinator.isVisualizerVisible ? 560 : 320)
    }

    private func revealFullScreenControlsTemporarily() {
        if !showFullScreenControls {
            showFullScreenControls = true
        }
        scheduleFullScreenAutoHide()
    }

    private func scheduleFullScreenAutoHide() {
        fullScreenHideTask?.cancel()
        fullScreenHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            if !Task.isCancelled && coordinator.isFullScreen {
                showFullScreenControls = false
            }
        }
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
            return .ignored
        }

        if press.modifiers.isEmpty {
            switch press.key {
            case .space:
                coordinator.togglePlayPause()
                return .handled
            case .leftArrow:
                coordinator.seekRelative(delta: -5.0)
                return .handled
            case .rightArrow:
                coordinator.seekRelative(delta: 5.0)
                return .handled
            default:
                if let ch = press.characters.first {
                    if let num = Int(String(ch)), (1...9).contains(num) {
                        coordinator.selectVisualizerByIndex(num)
                        return .handled
                    } else if ch == "0" {
                        coordinator.selectVisualizerByIndex(10)
                        return .handled
                    }
                }
            }
        }
        return .ignored
    }
}
