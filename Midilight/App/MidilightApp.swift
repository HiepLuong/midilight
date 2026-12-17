import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class MidilightAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct MidilightApp: App {
    @NSApplicationDelegateAdaptor(MidilightAppDelegate.self) private var appDelegate
    @State private var coordinator = AppCoordinator()

    var body: some Scene {
        WindowGroup("Midilight") {
            MainWindowView(coordinator: coordinator)
                .onOpenURL { url in
                    coordinator.handleDroppedURLs([url], autoPlayFirstMIDI: true)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Midilight & Licenses...") {
                    coordinator.isAboutPresented = true
                }
            }

            CommandGroup(after: .newItem) {
                Button("Open MIDI Files...") {
                    openMIDIPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Preset Studio & Importer...") {
                    coordinator.isPresetStudioPresented = true
                }
                .keyboardShortcut("e", modifiers: .command)
            }

            CommandMenu("Playback") {
                Button(coordinator.isPlaying ? "Pause" : "Play") {
                    coordinator.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])

                Divider()

                Button("Previous Track") {
                    coordinator.previousTrack()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)

                Button("Next Track") {
                    coordinator.nextTrack()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)

                Button("Seek Backward 5s") {
                    coordinator.seekRelative(delta: -5.0)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])

                Button("Seek Forward 5s") {
                    coordinator.seekRelative(delta: 5.0)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])

                Divider()

                Toggle("Solo Piano / Full GM Mode", isOn: Binding(
                    get: { coordinator.isGMModeEnabled },
                    set: { _ in coordinator.toggleGMMode() }
                ))
            }

            CommandMenu("View") {
                Button(coordinator.isVisualizerVisible ? "Hide Visualizer" : "Show Visualizer") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        coordinator.toggleVisualizerVisibility()
                    }
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Button("Toggle Playlist Drawer") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        coordinator.isPlaylistExpanded.toggle()
                    }
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("Toggle Fullscreen") {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                }
                .keyboardShortcut("f", modifiers: .command)

                Divider()

                ForEach(1...9, id: \.self) { idx in
                    Button("Visualizer Preset \(idx)") {
                        coordinator.selectVisualizerByIndex(idx)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx)")), modifiers: [])
                }
            }
        }
    }

    private func openMIDIPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType.midi]
        panel.prompt = "Open"
        if panel.runModal() == .OK {
            coordinator.handleDroppedURLs(panel.urls, autoPlayFirstMIDI: true)
        }
    }
}
