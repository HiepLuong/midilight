import AppKit
import SwiftUI

/// Transport & quick-control bar directly beneath the full-width visualizer.
struct TransportBarView: View {
    @Bindable var coordinator: AppCoordinator
    var isFloatingOverlay: Bool = false
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    private let tempoOptions: [Double] = [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5]

    var body: some View {
        VStack(spacing: 6) {
            // Track Title & Scrubber Row
            HStack(spacing: 10) {
                Text(coordinator.currentTrack?.title ?? "No Track Selected")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(coordinator.currentTrack == nil ? .secondary : .primary)
                    .lineLimit(1)

                if let track = coordinator.currentTrack {
                    Text(track.formattedBPM)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }

                Spacer()
            }

            HStack(spacing: 8) {
                Text(formatTime(isScrubbing ? scrubValue : coordinator.currentTime))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubValue : coordinator.currentTime },
                        set: { newVal in
                            scrubValue = newVal
                            if !isScrubbing {
                                coordinator.seek(to: newVal)
                            }
                        }
                    ),
                    in: 0...max(0.1, coordinator.duration),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            coordinator.seek(to: scrubValue)
                        }
                    }
                )
                .disabled(coordinator.currentTrack == nil)

                Text(formatTime(coordinator.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .leading)
            }

            // Main Controls Row
            HStack(spacing: 12) {
                // Left: Playback Controls
                HStack(spacing: 6) {
                    Button {
                        coordinator.playlistStore.isShuffleEnabled.toggle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(coordinator.playlistStore.isShuffleEnabled ? Color.accentColor : .secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Shuffle")

                    Button {
                        coordinator.previousTrack()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Previous Track (⌘←)")

                    Button {
                        coordinator.togglePlayPause()
                    } label: {
                        Image(systemName: coordinator.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .help("Play / Pause (Space)")

                    Button {
                        coordinator.nextTrack()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Next Track (⌘→)")

                    Button {
                        coordinator.playlistStore.repeatMode = coordinator.playlistStore.repeatMode.next
                    } label: {
                        Image(systemName: coordinator.playlistStore.repeatMode.symbolName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(coordinator.playlistStore.repeatMode == .off ? .secondary : Color.accentColor)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Repeat: \(coordinator.playlistStore.repeatMode.rawValue.capitalized)")
                }

                Divider().frame(height: 18)

                // Tempo Scaling (0.5x – 1.5x)
                Menu {
                    ForEach(tempoOptions, id: \.self) { scale in
                        Button {
                            coordinator.setTempoScale(scale)
                        } label: {
                            HStack {
                                Text(String(format: "%.2gx", scale))
                                if abs(coordinator.tempoScale - scale) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(String(format: "%.2gx", coordinator.tempoScale))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Tempo Speed (Pitch-Preserving)")

                // Unambiguous 2-segment Solo Piano | Full GM switcher
                HStack(spacing: 2) {
                    Button {
                        if coordinator.isGMModeEnabled {
                            coordinator.toggleGMMode()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pianokeys")
                                .font(.system(size: 10))
                            Text("Solo Piano")
                                .font(.system(size: 11, weight: !coordinator.isGMModeEnabled ? .semibold : .regular))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(!coordinator.isGMModeEnabled ? .white : .secondary)
                        .background(
                            !coordinator.isGMModeEnabled ? Color.accentColor.opacity(0.85) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        if !coordinator.isGMModeEnabled {
                            coordinator.toggleGMMode()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "guitars")
                                .font(.system(size: 10))
                            Text("Full GM")
                                .font(.system(size: 11, weight: coordinator.isGMModeEnabled ? .semibold : .regular))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(coordinator.isGMModeEnabled ? .white : .secondary)
                        .background(
                            coordinator.isGMModeEnabled ? Color.accentColor.opacity(0.85) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(2)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.10), lineWidth: 0.75))
                .help("Solo Piano uses your active Piano SoundFont (mutes drums); Full GM plays all General MIDI instruments")

                Spacer()

                // Right: Volume, Fullscreen, Playlist Collapse Toggle
                HStack(spacing: 6) {
                    Button {
                        coordinator.toggleMute()
                    } label: {
                        Image(systemName: coordinator.isMuted || coordinator.masterVolume == 0
                              ? "speaker.slash.fill"
                              : (coordinator.masterVolume < 0.45 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Mute / Unmute")

                    Slider(
                        value: Binding(
                            get: { Double(coordinator.isMuted ? 0 : coordinator.masterVolume) },
                            set: { coordinator.setMasterVolume(Float($0)) }
                        ),
                        in: 0...1
                    )
                    .frame(width: 84)

                    if !coordinator.isFullScreen {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                coordinator.toggleVisualizerVisibility()
                            }
                        } label: {
                            Image(systemName: coordinator.isVisualizerVisible ? "sparkles" : "eye.slash")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(coordinator.isVisualizerVisible ? Color.accentColor : .secondary)
                                .frame(width: 26, height: 26)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help(coordinator.isVisualizerVisible ? "Hide Visualizer (⌘⇧V)" : "Show Visualizer (⌘⇧V)")
                    }

                    Button {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    } label: {
                        Image(systemName: coordinator.isFullScreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Fullscreen (⌘F)")

                    if !coordinator.isFullScreen {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                coordinator.isPlaylistExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "list.bullet")
                                Image(systemName: coordinator.isPlaylistExpanded ? "chevron.down" : "chevron.up")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(coordinator.isPlaylistExpanded ? Color.accentColor : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("Toggle Playlist Drawer (⌘L)")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            if isFloatingOverlay {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
            } else {
                Color(nsColor: NSColor(calibratedWhite: 0.08, alpha: 1.0))
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }
}
