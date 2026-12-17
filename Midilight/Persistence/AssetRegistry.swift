import Foundation
import Metal
import Observation

public enum AssetImportResult: Sendable {
    case piano(PianoPreset)
    case environment(EnvironmentPreset)
    case masterFX(MasterFXPreset)
    case visualizer(VisualizerPreset)
    case customShader(shaderID: String, url: URL)
}

public enum AssetRegistryError: LocalizedError {
    case unsupportedFileType(String)
    case invalidPresetJSON(String)
    case shaderCompilationFailed(String)
    case cannotDeleteBuiltIn
    case metalUnavailable

    public var errorDescription: String? {
        switch self {
        case .unsupportedFileType(let name):
            return "Unsupported asset file: '\(name)'. Supported: .sf2, .dls, .env.json, .fx.json, .viz.json, .metal."
        case .invalidPresetJSON(let detail):
            return "Invalid preset JSON: \(detail)"
        case .shaderCompilationFailed(let compilerError):
            return "Metal shader compilation failed:\n\(compilerError)"
        case .cannotDeleteBuiltIn:
            return "Built-in presets cannot be deleted. Duplicate it to create an editable copy."
        case .metalUnavailable:
            return "Metal GPU device is unavailable for shader validation."
        }
    }
}

/// Unified file-based registry merging read-only bundled presets with user presets
/// stored under `~/Library/Application Support/Midilight/`.
@Observable
@MainActor
public final class AssetRegistry {
    public private(set) var pianos: [PianoPreset] = []
    public private(set) var environments: [EnvironmentPreset] = []
    public private(set) var masterFXPresets: [MasterFXPreset] = []
    public private(set) var visualizers: [VisualizerPreset] = []
    public private(set) var customShaders: [String: URL] = [:]

    public let userRootURL: URL
    public let soundFontsDir: URL
    public let environmentsDir: URL
    public let masterFXDir: URL
    public let visualizersDir: URL
    public let shadersDir: URL

    private let bundle: Bundle
    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    public init(userRootURL: URL? = nil, bundle: Bundle = .main) {
        self.bundle = bundle
        let root: URL
        if let customRoot = userRootURL {
            root = customRoot
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            root = appSupport.appendingPathComponent("Midilight", isDirectory: true)
        }
        self.userRootURL = root
        self.soundFontsDir = root.appendingPathComponent("SoundFonts", isDirectory: true)
        self.environmentsDir = root.appendingPathComponent("Environments", isDirectory: true)
        self.masterFXDir = root.appendingPathComponent("MasterFX", isDirectory: true)
        self.visualizersDir = root.appendingPathComponent("Visualizers", isDirectory: true)
        self.shadersDir = visualizersDir.appendingPathComponent("Shaders", isDirectory: true)

        ensureDirectoriesExist()
        reloadAll()
    }

    private func ensureDirectoriesExist() {
        for dir in [userRootURL, soundFontsDir, environmentsDir, masterFXDir, visualizersDir, shadersDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public func reloadAll() {
        reloadPianos()
        reloadEnvironments()
        reloadMasterFX()
        reloadCustomShaders()
        reloadVisualizers()
    }

    // MARK: - Loading (Bundle + User Support)

    private func bundleSubdir(_ name: String) -> URL? {
        bundle.resourceURL?.appendingPathComponent("Resources/\(name)", isDirectory: true)
    }

    private func reloadPianos() {
        var loaded: [PianoPreset] = []

        // 0. Built-in macOS Concert Grand (Apple CoreAudio DLS, Program 0) — crisp, bright grand
        let systemDLS = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
        if fm.fileExists(atPath: systemDLS.path) {
            loaded.append(PianoPreset(
                id: "apple-concert-grand-dls",
                name: "Concert Grand (System DLS)",
                soundFontFile: "gs_instruments.dls",
                bankMSB: 121,
                bankLSB: 0,
                program: 0,
                gainDB: 0.0,
                author: "Apple CoreAudio",
                license: "macOS System Built-In",
                description: "Bright, expressive concert grand piano built into macOS CoreAudio.",
                isBuiltIn: true,
                soundFontURL: systemDLS
            ))
        }

        // 1. Bundled SoundFonts
        if let dir = bundleSubdir("SoundFonts") {
            loaded.append(contentsOf: loadPianos(from: dir, isBuiltIn: true))
        }
        // 2. User SoundFonts
        loaded.append(contentsOf: loadPianos(from: soundFontsDir, isBuiltIn: false))
        pianos = loaded
    }

    private func loadPianos(from dir: URL, isBuiltIn: Bool) -> [PianoPreset] {
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var results: [PianoPreset] = []
        var referencedFiles = Set<String>()

        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.lastPathComponent.hasSuffix(".piano.json") {
            if let data = try? Data(contentsOf: url), var preset = try? decoder.decode(PianoPreset.self, from: data) {
                let sfURL = dir.appendingPathComponent(preset.soundFontFile)
                if fm.fileExists(atPath: sfURL.path) {
                    preset.isBuiltIn = isBuiltIn
                    preset.soundFontURL = sfURL
                    preset.presetFileURL = url
                    if preset.gainDB == 0.0 && (preset.id == "steinway-classic-d" || preset.id == "bosendorfer-280vc") {
                        preset.gainDB = 4.0
                    }
                    results.append(preset)
                    referencedFiles.insert(preset.soundFontFile)
                }
            }
        }

        // Also surface any bare .sf2 / .dls files placed directly in user SoundFonts/ without a sidecar
        if !isBuiltIn {
            for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = url.pathExtension.lowercased()
                if (ext == "sf2" || ext == "dls") && !referencedFiles.contains(url.lastPathComponent) {
                    let name = url.deletingPathExtension().lastPathComponent
                    results.append(PianoPreset(
                        id: "user-\(name.lowercased())",
                        name: name,
                        soundFontFile: url.lastPathComponent,
                        isBuiltIn: false,
                        soundFontURL: url
                    ))
                }
            }
        }
        return results
    }

    private func reloadEnvironments() {
        var loaded: [EnvironmentPreset] = []
        if let dir = bundleSubdir("Environments") {
            loaded.append(contentsOf: loadJSONPresets(EnvironmentPreset.self, from: dir, suffix: ".env.json", isBuiltIn: true) { preset, url in
                var p = preset; p.isBuiltIn = true; p.fileURL = url; return p
            })
        }
        loaded.append(contentsOf: loadJSONPresets(EnvironmentPreset.self, from: environmentsDir, suffix: ".env.json", isBuiltIn: false) { preset, url in
            var p = preset; p.isBuiltIn = false; p.fileURL = url; return p
        })
        environments = loaded
    }

    private func reloadMasterFX() {
        var loaded: [MasterFXPreset] = []
        if let dir = bundleSubdir("MasterFX") {
            loaded.append(contentsOf: loadJSONPresets(MasterFXPreset.self, from: dir, suffix: ".fx.json", isBuiltIn: true) { preset, url in
                var p = preset; p.isBuiltIn = true; p.fileURL = url; return p
            })
        }
        loaded.append(contentsOf: loadJSONPresets(MasterFXPreset.self, from: masterFXDir, suffix: ".fx.json", isBuiltIn: false) { preset, url in
            var p = preset; p.isBuiltIn = false; p.fileURL = url; return p
        })
        masterFXPresets = loaded
    }

    private func reloadVisualizers() {
        var loaded: [VisualizerPreset] = []
        if let dir = bundleSubdir("Visualizers") {
            loaded.append(contentsOf: loadJSONPresets(VisualizerPreset.self, from: dir, suffix: ".viz.json", isBuiltIn: true) { preset, url in
                var p = preset; p.isBuiltIn = true; p.fileURL = url; return p
            })
        }
        loaded.append(contentsOf: loadJSONPresets(VisualizerPreset.self, from: visualizersDir, suffix: ".viz.json", isBuiltIn: false) { preset, url in
            var p = preset; p.isBuiltIn = false; p.fileURL = url; return p
        })
        visualizers = loaded
    }

    private func reloadCustomShaders() {
        guard let urls = try? fm.contentsOfDirectory(at: shadersDir, includingPropertiesForKeys: nil) else {
            customShaders = [:]
            return
        }
        var map: [String: URL] = [:]
        for url in urls where url.pathExtension.lowercased() == "metal" {
            let stem = url.deletingPathExtension().lastPathComponent
            map[stem] = url
        }
        customShaders = map
    }

    private func loadJSONPresets<T: Decodable>(
        _ type: T.Type,
        from dir: URL,
        suffix: String,
        isBuiltIn: Bool,
        decorate: (T, URL) -> T
    ) -> [T] {
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return urls
            .filter { $0.lastPathComponent.hasSuffix(suffix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let decoded = try? decoder.decode(T.self, from: data) else {
                    return nil
                }
                return decorate(decoded, url)
            }
    }

    // MARK: - Save & Delete

    @discardableResult
    public func saveEnvironment(_ preset: EnvironmentPreset) throws -> EnvironmentPreset {
        var copy = preset
        copy.isBuiltIn = false
        let fileURL = copy.fileURL ?? environmentsDir.appendingPathComponent("\(sanitizedFilename(copy.name))_\(copy.id.prefix(6)).env.json")
        let data = try encoder.encode(copy)
        try data.write(to: fileURL, options: .atomic)
        copy.fileURL = fileURL
        reloadEnvironments()
        return copy
    }

    public func deleteEnvironment(_ preset: EnvironmentPreset) throws {
        guard !preset.isBuiltIn, let url = preset.fileURL else { throw AssetRegistryError.cannotDeleteBuiltIn }
        try fm.removeItem(at: url)
        reloadEnvironments()
    }

    @discardableResult
    public func saveMasterFX(_ preset: MasterFXPreset) throws -> MasterFXPreset {
        var copy = preset
        copy.isBuiltIn = false
        let fileURL = copy.fileURL ?? masterFXDir.appendingPathComponent("\(sanitizedFilename(copy.name))_\(copy.id.prefix(6)).fx.json")
        let data = try encoder.encode(copy)
        try data.write(to: fileURL, options: .atomic)
        copy.fileURL = fileURL
        reloadMasterFX()
        return copy
    }

    public func deleteMasterFX(_ preset: MasterFXPreset) throws {
        guard !preset.isBuiltIn, let url = preset.fileURL else { throw AssetRegistryError.cannotDeleteBuiltIn }
        try fm.removeItem(at: url)
        reloadMasterFX()
    }

    @discardableResult
    public func saveVisualizer(_ preset: VisualizerPreset) throws -> VisualizerPreset {
        var copy = preset
        copy.isBuiltIn = false
        let fileURL = copy.fileURL ?? visualizersDir.appendingPathComponent("\(sanitizedFilename(copy.name))_\(copy.id.prefix(6)).viz.json")
        let data = try encoder.encode(copy)
        try data.write(to: fileURL, options: .atomic)
        copy.fileURL = fileURL
        reloadVisualizers()
        return copy
    }

    public func deleteVisualizer(_ preset: VisualizerPreset) throws {
        guard !preset.isBuiltIn, let url = preset.fileURL else { throw AssetRegistryError.cannotDeleteBuiltIn }
        try fm.removeItem(at: url)
        reloadVisualizers()
    }

    public func uninstallPiano(_ preset: PianoPreset) throws {
        guard !preset.isBuiltIn else { throw AssetRegistryError.cannotDeleteBuiltIn }
        if let sfURL = preset.soundFontURL, fm.fileExists(atPath: sfURL.path) {
            try fm.removeItem(at: sfURL)
        }
        if let sidecarURL = preset.presetFileURL, fm.fileExists(atPath: sidecarURL.path) {
            try fm.removeItem(at: sidecarURL)
        }
        reloadPianos()
    }

    public func registerDownloadedPiano(entry: SoundFontCatalogEntry, localSoundFontURL: URL) throws -> PianoPreset {
        let preset = PianoPreset(
            id: entry.id,
            name: entry.name,
            soundFontFile: localSoundFontURL.lastPathComponent,
            bankMSB: entry.bankMSB,
            bankLSB: entry.bankLSB,
            program: entry.program,
            gainDB: 0.0,
            author: entry.author,
            license: entry.license,
            description: entry.description,
            isBuiltIn: false,
            soundFontURL: localSoundFontURL
        )
        let sidecarURL = soundFontsDir.appendingPathComponent("\(entry.id).piano.json")
        let data = try encoder.encode(preset)
        try data.write(to: sidecarURL, options: .atomic)
        reloadPianos()
        return pianos.first(where: { $0.id == entry.id }) ?? preset
    }

    // MARK: - Universal File Importer (.sf2, .dls, .env.json, .fx.json, .viz.json, .metal)

    public func importFile(at sourceURL: URL) throws -> AssetImportResult {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let filename = sourceURL.lastPathComponent
        let lower = filename.lowercased()

        if lower.hasSuffix(".sf2") || lower.hasSuffix(".dls") {
            let destURL = soundFontsDir.appendingPathComponent(filename)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: sourceURL, to: destURL)
            let stem = sourceURL.deletingPathExtension().lastPathComponent
            let id = "user-\(sanitizedFilename(stem))-\(UUID().uuidString.prefix(4))"
            let preset = PianoPreset(
                id: id,
                name: stem,
                soundFontFile: filename,
                author: "User Imported",
                license: "Local File",
                description: "Imported from \(filename)"
            )
            let sidecarURL = soundFontsDir.appendingPathComponent("\(id).piano.json")
            try encoder.encode(preset).write(to: sidecarURL, options: .atomic)
            reloadPianos()
            let saved = pianos.first(where: { $0.id == id }) ?? preset
            return .piano(saved)
        }

        if lower.hasSuffix(".env.json") {
            let data = try Data(contentsOf: sourceURL)
            do {
                var preset = try decoder.decode(EnvironmentPreset.self, from: data)
                preset.id = UUID().uuidString
                preset.fileURL = nil
                let saved = try saveEnvironment(preset)
                return .environment(saved)
            } catch {
                throw AssetRegistryError.invalidPresetJSON(error.localizedDescription)
            }
        }

        if lower.hasSuffix(".fx.json") {
            let data = try Data(contentsOf: sourceURL)
            do {
                var preset = try decoder.decode(MasterFXPreset.self, from: data)
                preset.id = UUID().uuidString
                preset.fileURL = nil
                let saved = try saveMasterFX(preset)
                return .masterFX(saved)
            } catch {
                throw AssetRegistryError.invalidPresetJSON(error.localizedDescription)
            }
        }

        if lower.hasSuffix(".viz.json") {
            let data = try Data(contentsOf: sourceURL)
            do {
                var preset = try decoder.decode(VisualizerPreset.self, from: data)
                preset.id = UUID().uuidString
                preset.fileURL = nil
                let saved = try saveVisualizer(preset)
                return .visualizer(saved)
            } catch {
                throw AssetRegistryError.invalidPresetJSON(error.localizedDescription)
            }
        }

        if lower.hasSuffix(".metal") {
            let source = try String(contentsOf: sourceURL, encoding: .utf8)
            try validateMetalShaderSource(source)
            let stem = sanitizedFilename(sourceURL.deletingPathExtension().lastPathComponent)
            let destURL = shadersDir.appendingPathComponent("\(stem).metal")
            try source.write(to: destURL, atomically: true, encoding: .utf8)
            reloadCustomShaders()
            return .customShader(shaderID: stem, url: destURL)
        }

        throw AssetRegistryError.unsupportedFileType(filename)
    }

    /// Validates that a user-provided `.metal` file compiles cleanly and exposes a fragment function.
    public func validateMetalShaderSource(_ source: String) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw AssetRegistryError.metalUnavailable
        }
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let hasFragment = library.functionNames.contains { name in
                library.makeFunction(name: name)?.functionType == .fragment
            }
            guard hasFragment else {
                throw AssetRegistryError.shaderCompilationFailed("Shader compiled, but no `fragment` entry point was found.")
            }
        } catch let err as AssetRegistryError {
            throw err
        } catch {
            throw AssetRegistryError.shaderCompilationFailed(error.localizedDescription)
        }
    }

    /// Returns all available shader IDs (built-in + user-imported custom `.metal` shaders).
    public var availableShaders: [(id: String, label: String)] {
        var list = VisualizerPreset.builtInShaderIDs
        for key in customShaders.keys.sorted() {
            list.append((id: key, label: "\(key) (Custom Metal)"))
        }
        return list
    }

    public func exportData<T: Encodable>(for preset: T) throws -> Data {
        try encoder.encode(preset)
    }

    private func sanitizedFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .unicodeScalars
            .filter { allowed.contains($0) }
        let str = String(String.UnicodeScalarView(cleaned))
        return str.isEmpty ? "preset" : String(str.prefix(40))
    }
}
