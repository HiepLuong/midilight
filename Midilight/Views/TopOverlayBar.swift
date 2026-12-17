import SwiftUI

/// Independent quick-switchers for Piano, Environment, Master FX, and Visualizer presets,
/// plus the Preset Editor & Importer trigger.
struct TopOverlayBar: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        HStack(spacing: 8) {
            // Piano Switcher
            Menu {
                ForEach(coordinator.assetRegistry.pianos) { piano in
                    Button {
                        coordinator.selectPiano(piano)
                    } label: {
                        HStack {
                            Text(piano.name)
                            if piano.id == coordinator.activePiano?.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button("Import or Download Pianos...") {
                    coordinator.isPresetStudioPresented = true
                }
            } label: {
                overlayPill(
                    icon: "pianokeys",
                    title: coordinator.isSwitchingPiano ? "Loading..." : (coordinator.activePiano?.name ?? "Piano")
                )
            }
            .menuStyle(.borderlessButton)

            // Environment Switcher
            Menu {
                ForEach(coordinator.assetRegistry.environments) { env in
                    Button {
                        coordinator.selectEnvironment(env)
                    } label: {
                        HStack {
                            Text(env.name)
                            if env.id == coordinator.activeEnvironment.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                overlayPill(icon: "building.columns", title: coordinator.activeEnvironment.name)
            }
            .menuStyle(.borderlessButton)

            // Master FX Switcher
            Menu {
                ForEach(coordinator.assetRegistry.masterFXPresets) { fx in
                    Button {
                        coordinator.selectMasterFX(fx)
                    } label: {
                        HStack {
                            Text(fx.name)
                            if fx.id == coordinator.activeMasterFX.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                overlayPill(icon: "slider.horizontal.3", title: coordinator.activeMasterFX.name)
            }
            .menuStyle(.borderlessButton)

            // Visualizer Switcher
            Menu {
                ForEach(Array(coordinator.assetRegistry.visualizers.enumerated()), id: \.element.id) { idx, viz in
                    Button {
                        coordinator.selectVisualizer(viz, crossfade: true)
                    } label: {
                        HStack {
                            Text("\(idx + 1). \(viz.name)")
                            if viz.id == coordinator.activeVisualizer.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                overlayPill(icon: "sparkles", title: coordinator.activeVisualizer.name)
            }
            .menuStyle(.borderlessButton)

            Spacer()

            // Preset Editor & Importer
            Button {
                coordinator.isPresetStudioPresented = true
            } label: {
                overlayPill(icon: "wrench.and.screwdriver", title: "Edit")
            }
            .buttonStyle(.plain)
            .help("Open Preset Editor & Importer (⌘E)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.68), Color.black.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func overlayPill(icon: String, title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial.opacity(0.65), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
    }
}
