import AppKit
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

/// `NSViewRepresentable` wrapping `MTKView` with automatic window occlusion/minimize GPU pause
/// and double-click fullscreen support.
struct MetalCanvasRepresentable: NSViewRepresentable {
    let renderer: MetalVisualizerRenderer?
    let customShaderResolver: (String) -> URL?
    let onDoubleClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(renderer: renderer)
    }

    func makeNSView(context: Context) -> InteractiveMTKView {
        let view = InteractiveMTKView()
        view.onDoubleClick = onDoubleClick
        view.layer?.isOpaque = true
        renderer?.attach(to: view, customShaderResolver: customShaderResolver)
        context.coordinator.observeWindow(of: view)
        return view
    }

    func updateNSView(_ nsView: InteractiveMTKView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        context.coordinator.observeWindow(of: nsView)
    }

    @MainActor
    final class Coordinator {
        weak var renderer: MetalVisualizerRenderer?
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(renderer: MetalVisualizerRenderer?) {
            self.renderer = renderer
        }

        deinit {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func observeWindow(of view: NSView) {
            guard let window = view.window, window !== observedWindow else { return }
            for obs in observers { NotificationCenter.default.removeObserver(obs) }
            observers.removeAll()
            observedWindow = window

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self, weak window] _ in
                Task { @MainActor in
                    guard let window else { return }
                    let visible = window.occlusionState.contains(.visible)
                    self?.renderer?.setWindowOccluded(!visible)
                }
            })
            observers.append(nc.addObserver(forName: NSWindow.willMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.renderer?.setWindowOccluded(true)
                }
            })
            observers.append(nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.renderer?.setWindowOccluded(false)
                }
            })
        }
    }
}

final class InteractiveMTKView: MTKView {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// Full-width centerpiece visualizer container supporting drag-and-drop,
/// double-click fullscreen, and 3-second idle auto-hide for the top overlay bar.
struct VisualizerContainerView: View {
    @Bindable var coordinator: AppCoordinator
    var showBuiltInTopBar: Bool = true
    @State private var isDropTargeted = false
    @State private var showOverlay = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .top) {
            if let renderer = coordinator.visualizerRenderer {
                MetalCanvasRepresentable(
                    renderer: renderer,
                    customShaderResolver: { id in coordinator.assetRegistry.customShaders[id] },
                    onDoubleClick: toggleFullscreen
                )
            } else {
                Color.black
                    .overlay {
                        Text("Metal GPU unavailable")
                            .foregroundStyle(.secondary)
                    }
            }

            // Empty-state hint when no track is loaded
            if coordinator.currentTrack == nil {
                VStack(spacing: 8) {
                    Image(systemName: "pianokeys")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.65))
                    Text("Drop .mid files, folders, or presets anywhere")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Double-click for fullscreen · Press 1–7 to switch visualizers")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Top overlay bar (auto-hides after 3s idle during playback in windowed mode)
            if showBuiltInTopBar {
                TopOverlayBar(coordinator: coordinator)
                    .opacity(showOverlay || !coordinator.isPlaying ? 1.0 : 0.0)
                    .animation(.easeInOut(duration: 0.25), value: showOverlay)
                    .animation(.easeInOut(duration: 0.25), value: coordinator.isPlaying)
            }

            // Status / error banner
            if let banner = coordinator.statusBannerMessage {
                Text(banner)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1))
                    .padding(.top, 54)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Drag-and-drop border highlight
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.12))
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealOverlayTemporarily()
            case .ended:
                scheduleAutoHide()
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileProviders(providers)
            return true
        }
    }

    private func revealOverlayTemporarily() {
        showOverlay = true
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard coordinator.isPlaying else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            if !Task.isCancelled && coordinator.isPlaying {
                showOverlay = false
            }
        }
    }

    private func toggleFullscreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    private func handleFileProviders(_ providers: [NSItemProvider]) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty {
                coordinator.handleDroppedURLs(urls, autoPlayFirstMIDI: true)
            }
        }
    }
}
