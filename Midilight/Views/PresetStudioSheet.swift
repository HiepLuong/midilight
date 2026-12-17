import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Tabbed Preset Editor & Importer (`PresetStudioSheet`) with live audio/visual preview
/// and portable file-based preset Save / Duplicate / Delete / Export / Import.
struct PresetStudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator

    @State private var selectedTab: StudioTab = .environment
    @State private var envDraft: EnvironmentPreset
    @State private var fxDraft: MasterFXPreset
    @State private var vizDraft: VisualizerPreset

    @State private var statusMessage: String?
    @State private var isErrorMessage: Bool = false
    @State private var isDropTargeted: Bool = false

    enum StudioTab: String, CaseIterable, Identifiable {
        case environment = "Environment"
        case masterFX = "Master FX"
        case visualizer = "Visualizer"
        case importCatalog = "Import & Catalog"
        var id: String { rawValue }
    }

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self._envDraft = State(initialValue: coordinator.activeEnvironment)
        self._fxDraft = State(initialValue: coordinator.activeMasterFX)
        self._vizDraft = State(initialValue: coordinator.activeVisualizer)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Preset Studio & Importer")
                    .font(.headline)
                Spacer()
                Picker("", selection: $selectedTab) {
                    ForEach(StudioTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            Group {
                switch selectedTab {
                case .environment:
                    environmentEditorTab
                case .masterFX:
                    masterFXEditorTab
                case .visualizer:
                    visualizerEditorTab
                case .importCatalog:
                    importAndCatalogTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let msg = statusMessage {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: isErrorMessage ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isErrorMessage ? .red : .green)
                    Text(msg)
                        .font(.caption)
                        .lineLimit(3)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.35))
            }
        }
        .frame(width: 660, height: 500)
        .preferredColorScheme(.dark)
    }

    // MARK: - Tab 1: Environment Editor

    private var environmentEditorTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Preset", selection: Binding(
                    get: { envDraft.id },
                    set: { id in
                        if let match = coordinator.assetRegistry.environments.first(where: { $0.id == id }) {
                            envDraft = match
                            coordinator.selectEnvironment(match)
                        }
                    }
                )) {
                    ForEach(coordinator.assetRegistry.environments) { env in
                        Text(env.isBuiltIn ? "\(env.name) (Built-in)" : env.name).tag(env.id)
                    }
                }
                .frame(maxWidth: 320)

                Spacer()

                Button("Export...") {
                    exportJSON(envDraft, suggestedName: "\(envDraft.name).env.json")
                }
                if !envDraft.isBuiltIn {
                    Button("Delete", role: .destructive) {
                        do {
                            try coordinator.assetRegistry.deleteEnvironment(envDraft)
                            if let first = coordinator.assetRegistry.environments.first {
                                envDraft = first
                                coordinator.selectEnvironment(first)
                            }
                            setStatus("Deleted environment preset.", isError: false)
                        } catch {
                            setStatus(error.localizedDescription, isError: true)
                        }
                    }
                }
            }

            Form {
                TextField("Preset Name", text: $envDraft.name)

                Picker("Acoustic Room Space", selection: $envDraft.roomType) {
                    ForEach(ReverbRoomType.allCases) { room in
                        Text(room.displayName).tag(room)
                    }
                }

                sliderRow("Base Wet / Dry Mix", value: $envDraft.wetDryMix, range: 0...100, unit: "%")
                sliderRow("Room EQ Frequency", value: $envDraft.roomEQFrequency, range: 250...4000, unit: "Hz")
                sliderRow("Room EQ Gain", value: $envDraft.roomEQGainDB, range: -6...6, unit: "dB")
                sliderRow("Room EQ Bandwidth", value: $envDraft.roomEQBandwidth, range: 0.4...2.5, unit: "oct")
            }
            .formStyle(.grouped)
            .onChange(of: envDraft) { _, updated in
                coordinator.selectEnvironment(updated)
            }

            HStack {
                Text("Changes preview live in real time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save as New Copy") {
                    var copy = envDraft
                    copy.id = UUID().uuidString
                    copy.fileURL = nil
                    if copy.name == coordinator.activeEnvironment.name {
                        copy.name += " Copy"
                    }
                    saveEnvironment(copy)
                }
                if !envDraft.isBuiltIn {
                    Button("Save") {
                        saveEnvironment(envDraft)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
    }

    private func saveEnvironment(_ preset: EnvironmentPreset) {
        do {
            let saved = try coordinator.assetRegistry.saveEnvironment(preset)
            envDraft = saved
            coordinator.selectEnvironment(saved)
            setStatus("Saved '\(saved.name).env.json'.", isError: false)
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Tab 2: Master FX Editor

    private var masterFXEditorTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Preset", selection: Binding(
                    get: { fxDraft.id },
                    set: { id in
                        if let match = coordinator.assetRegistry.masterFXPresets.first(where: { $0.id == id }) {
                            fxDraft = match
                            coordinator.selectMasterFX(match)
                        }
                    }
                )) {
                    ForEach(coordinator.assetRegistry.masterFXPresets) { fx in
                        Text(fx.isBuiltIn ? "\(fx.name) (Built-in)" : fx.name).tag(fx.id)
                    }
                }
                .frame(maxWidth: 320)

                Spacer()

                Button("Export...") {
                    exportJSON(fxDraft, suggestedName: "\(fxDraft.name).fx.json")
                }
                if !fxDraft.isBuiltIn {
                    Button("Delete", role: .destructive) {
                        do {
                            try coordinator.assetRegistry.deleteMasterFX(fxDraft)
                            if let first = coordinator.assetRegistry.masterFXPresets.first {
                                fxDraft = first
                                coordinator.selectMasterFX(first)
                            }
                            setStatus("Deleted Master FX preset.", isError: false)
                        } catch {
                            setStatus(error.localizedDescription, isError: true)
                        }
                    }
                }
            }

            Form {
                TextField("Preset Name", text: $fxDraft.name)
                sliderRow("Warmth (180 Hz Low Shelf)", value: $fxDraft.warmthDB, range: -9...9, unit: "dB")
                sliderRow("Brightness (3.2 kHz High Shelf)", value: $fxDraft.brightnessDB, range: -9...9, unit: "dB")
                sliderRow("Reverb Offset", value: $fxDraft.reverbOffset, range: -40...40, unit: "%")
                sliderRow("Output Trim", value: $fxDraft.outputTrimDB, range: -12...6, unit: "dB")
            }
            .formStyle(.grouped)
            .onChange(of: fxDraft) { _, updated in
                coordinator.selectMasterFX(updated)
            }

            HStack {
                Text("EQ & reverb offsets apply live to the audio bus.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save as New Copy") {
                    var copy = fxDraft
                    copy.id = UUID().uuidString
                    copy.fileURL = nil
                    if copy.name == coordinator.activeMasterFX.name {
                        copy.name += " Copy"
                    }
                    saveMasterFX(copy)
                }
                if !fxDraft.isBuiltIn {
                    Button("Save") {
                        saveMasterFX(fxDraft)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
    }

    private func saveMasterFX(_ preset: MasterFXPreset) {
        do {
            let saved = try coordinator.assetRegistry.saveMasterFX(preset)
            fxDraft = saved
            coordinator.selectMasterFX(saved)
            setStatus("Saved '\(saved.name).fx.json'.", isError: false)
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Tab 3: Visualizer Preset Editor

    private var visualizerEditorTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Preset", selection: Binding(
                    get: { vizDraft.id },
                    set: { id in
                        if let match = coordinator.assetRegistry.visualizers.first(where: { $0.id == id }) {
                            vizDraft = match
                            coordinator.selectVisualizer(match, crossfade: true)
                        }
                    }
                )) {
                    ForEach(coordinator.assetRegistry.visualizers) { viz in
                        Text(viz.isBuiltIn ? "\(viz.name) (Built-in)" : viz.name).tag(viz.id)
                    }
                }
                .frame(maxWidth: 320)

                Spacer()

                Button("Export...") {
                    exportJSON(vizDraft, suggestedName: "\(vizDraft.name).viz.json")
                }
                if !vizDraft.isBuiltIn {
                    Button("Delete", role: .destructive) {
                        do {
                            try coordinator.assetRegistry.deleteVisualizer(vizDraft)
                            if let first = coordinator.assetRegistry.visualizers.first {
                                vizDraft = first
                                coordinator.selectVisualizer(first, crossfade: true)
                            }
                            setStatus("Deleted visualizer preset.", isError: false)
                        } catch {
                            setStatus(error.localizedDescription, isError: true)
                        }
                    }
                }
            }

            Form {
                TextField("Preset Name", text: $vizDraft.name)

                Picker("Base Shader Engine", selection: $vizDraft.shaderID) {
                    ForEach(coordinator.assetRegistry.availableShaders, id: \.id) { shader in
                        Text(shader.label).tag(shader.id)
                    }
                }

                Toggle("Enable Ping-Pong Echo Feedback", isOn: $vizDraft.usesFeedback)

                HStack(spacing: 20) {
                    colorPicker("Primary", hex: $vizDraft.primaryColor)
                    colorPicker("Secondary", hex: $vizDraft.secondaryColor)
                    colorPicker("Accent", hex: $vizDraft.accentColor)
                }

                sliderRow("Feedback Decay / Trail Length", value: $vizDraft.feedbackDecay, range: 0.0...0.96, unit: "")
                sliderRow("Motion Speed", value: $vizDraft.motionSpeed, range: 0.2...2.5, unit: "x")
                sliderRow("Audio FFT Sensitivity", value: $vizDraft.audioSensitivity, range: 0.2...2.5, unit: "x")
                sliderRow("MIDI Key Sensitivity", value: $vizDraft.midiSensitivity, range: 0.2...2.5, unit: "x")
                sliderRow("Sustain Glow Intensity", value: $vizDraft.sustainGlow, range: 0.0...2.0, unit: "x")
            }
            .formStyle(.grouped)
            .onChange(of: vizDraft) { _, updated in
                coordinator.selectVisualizer(updated, crossfade: false)
            }

            HStack {
                Text("Colors & shader parameters update the live Metal canvas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save as New Copy") {
                    var copy = vizDraft
                    copy.id = UUID().uuidString
                    copy.fileURL = nil
                    if copy.name == coordinator.activeVisualizer.name {
                        copy.name += " Custom"
                    }
                    saveVisualizer(copy)
                }
                if !vizDraft.isBuiltIn {
                    Button("Save") {
                        saveVisualizer(vizDraft)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
    }

    private func saveVisualizer(_ preset: VisualizerPreset) {
        do {
            let saved = try coordinator.assetRegistry.saveVisualizer(preset)
            vizDraft = saved
            coordinator.selectVisualizer(saved, crossfade: false)
            setStatus("Saved '\(saved.name).viz.json'.", isError: false)
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Tab 4: Universal Importer & GitHub Releases SoundFont Catalog

    private var importAndCatalogTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Local File Importer Drop Zone
                VStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.down.on.square")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.accentColor)
                    Text("Import Local Assets")
                        .font(.subheadline.bold())
                    Text("Drop or choose .sf2 / .dls SoundFonts, .env.json, .fx.json, .viz.json, or custom .metal shaders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Choose Files...") {
                        openAssetImportPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isDropTargeted ? Color.accentColor : Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                        .background(Color.white.opacity(isDropTargeted ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 10))
                )
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleAssetDrop(providers)
                    return true
                }

                // Curated GitHub Releases SoundFont Catalog
                HStack {
                    Text("Curated Piano SoundFonts (GitHub Releases)")
                        .font(.subheadline.bold())
                    Spacer()
                    Button("Refresh Catalog") {
                        Task { await coordinator.soundFontManager.refreshRemoteCatalog() }
                    }
                    .controlSize(.small)
                }

                ForEach(coordinator.soundFontManager.catalogEntries) { entry in
                    catalogCard(entry)
                }

                // Installed User / Downloaded Pianos (with Uninstall option)
                let userPianos = coordinator.assetRegistry.pianos.filter { !$0.isBuiltIn }
                if !userPianos.isEmpty {
                    Divider().padding(.vertical, 4)
                    Text("Installed Pianos (Manage & Uninstall)")
                        .font(.subheadline.bold())

                    ForEach(userPianos) { piano in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(piano.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("\(piano.soundFontFile) · \(piano.license)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if coordinator.activePiano?.id == piano.id {
                                Text("Active")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.15), in: Capsule())
                            }
                            Button(role: .destructive) {
                                coordinator.uninstallPiano(piano)
                                setStatus("Uninstalled '\(piano.name)'.", isError: false)
                            } label: {
                                Label("Uninstall", systemImage: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(16)
        }
    }

    private func catalogCard(_ entry: SoundFontCatalogEntry) -> some View {
        let state = coordinator.soundFontManager.downloadStates[entry.id] ?? .idle
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(entry.license)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    Text(entry.formattedSize)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text("\(entry.subtitle) — by \(entry.author)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entry.description)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            Spacer()

            switch state {
            case .idle:
                Button("Download") {
                    coordinator.soundFontManager.startDownload(for: entry)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            case .downloading(let progress):
                VStack(alignment: .trailing, spacing: 4) {
                    ProgressView(value: progress)
                        .frame(width: 90)
                    HStack(spacing: 6) {
                        Text("\(Int(progress * 100))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("Cancel") {
                            coordinator.soundFontManager.cancelDownload(for: entry.id)
                        }
                        .controlSize(.mini)
                    }
                }

            case .verifying:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Verifying...")
                        .font(.caption2)
                }

            case .installed:
                HStack(spacing: 8) {
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    if let installedPiano = coordinator.assetRegistry.pianos.first(where: { $0.id == entry.id && !$0.isBuiltIn }) {
                        Button(role: .destructive) {
                            coordinator.uninstallPiano(installedPiano)
                            setStatus("Uninstalled '\(installedPiano.name)'.", isError: false)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Uninstall \(entry.name)")
                    }
                }

            case .failed(let msg):
                VStack(alignment: .trailing, spacing: 3) {
                    Button("Retry") {
                        coordinator.soundFontManager.startDownload(for: entry)
                    }
                    .controlSize(.small)
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .frame(maxWidth: 140, alignment: .trailing)
                        .lineLimit(2)
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Helpers

    private func sliderRow(_ label: String, value: Binding<Float>, range: ClosedRange<Float>, unit: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Float($0) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .frame(width: 190)
            Text(unit.isEmpty ? String(format: "%.2f", value.wrappedValue) : String(format: "%.1f %@", value.wrappedValue, unit))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
    }

    private func colorPicker(_ title: String, hex: Binding<String>) -> some View {
        let binding = Binding<Color>(
            get: {
                let c = HexColorParser.simd3(from: hex.wrappedValue)
                return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
            },
            set: { newColor in
                if let nsColor = NSColor(newColor).usingColorSpace(.sRGB) {
                    let rgb = SIMD3<Float>(
                        Float(nsColor.redComponent),
                        Float(nsColor.greenComponent),
                        Float(nsColor.blueComponent)
                    )
                    hex.wrappedValue = HexColorParser.hex(from: rgb)
                }
            }
        )
        return ColorPicker(title, selection: binding, supportsOpacity: false)
    }

    private func exportJSON<T: Encodable>(_ preset: T, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try coordinator.assetRegistry.exportData(for: preset)
                try data.write(to: url, options: .atomic)
                setStatus("Exported to \(url.lastPathComponent).", isError: false)
            } catch {
                setStatus("Export failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func openAssetImportPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        if panel.runModal() == .OK {
            importURLs(panel.urls)
        }
    }

    private func handleAssetDrop(_ providers: [NSItemProvider]) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            importURLs(urls)
        }
    }

    private func importURLs(_ urls: [URL]) {
        for url in urls {
            do {
                let result = try coordinator.assetRegistry.importFile(at: url)
                switch result {
                case .piano(let p):
                    coordinator.selectPiano(p)
                    setStatus("Imported SoundFont: \(p.name)", isError: false)
                case .environment(let e):
                    envDraft = e
                    coordinator.selectEnvironment(e)
                    setStatus("Imported Environment: \(e.name)", isError: false)
                case .masterFX(let fx):
                    fxDraft = fx
                    coordinator.selectMasterFX(fx)
                    setStatus("Imported Master FX: \(fx.name)", isError: false)
                case .visualizer(let v):
                    vizDraft = v
                    coordinator.selectVisualizer(v)
                    setStatus("Imported Visualizer: \(v.name)", isError: false)
                case .customShader(let id, _):
                    vizDraft.shaderID = id
                    coordinator.selectVisualizer(vizDraft)
                    setStatus("Compiled & imported custom Metal shader: \(id)", isError: false)
                }
            } catch {
                setStatus(error.localizedDescription, isError: true)
            }
        }
    }

    private func setStatus(_ text: String, isError: Bool) {
        statusMessage = text
        isErrorMessage = isError
    }
}
