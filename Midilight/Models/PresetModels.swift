import AVFoundation
import Foundation
import simd

// MARK: - Piano Preset (.piano.json)

public struct PianoPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var soundFontFile: String
    public var bankMSB: UInt8
    public var bankLSB: UInt8
    public var program: UInt8
    public var gainDB: Float
    public var author: String
    public var license: String
    public var description: String

    /// Non-persisted runtime metadata populated by AssetRegistry.
    public var isBuiltIn: Bool = false
    public var soundFontURL: URL? = nil
    public var presetFileURL: URL? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, soundFontFile, bankMSB, bankLSB, program, gainDB, author, license, description
    }

    public init(
        id: String,
        name: String,
        soundFontFile: String,
        bankMSB: UInt8 = 121,
        bankLSB: UInt8 = 0,
        program: UInt8 = 0,
        gainDB: Float = 0.0,
        author: String = "Unknown",
        license: String = "User Imported",
        description: String = "",
        isBuiltIn: Bool = false,
        soundFontURL: URL? = nil,
        presetFileURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.soundFontFile = soundFontFile
        self.bankMSB = bankMSB
        self.bankLSB = bankLSB
        self.program = program
        self.gainDB = gainDB
        self.author = author
        self.license = license
        self.description = description
        self.isBuiltIn = isBuiltIn
        self.soundFontURL = soundFontURL
        self.presetFileURL = presetFileURL
    }
}

// MARK: - Acoustic Environment Preset (.env.json)

public enum ReverbRoomType: String, Codable, CaseIterable, Identifiable, Sendable {
    case smallRoom
    case mediumRoom
    case mediumChamber
    case largeHall2
    case cathedral

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smallRoom: return "Small Room"
        case .mediumRoom: return "Medium Room"
        case .mediumChamber: return "Medium Chamber"
        case .largeHall2: return "Large Concert Hall"
        case .cathedral: return "Cathedral"
        }
    }

    public var avPreset: AVAudioUnitReverbPreset {
        switch self {
        case .smallRoom: return .smallRoom
        case .mediumRoom: return .mediumRoom
        case .mediumChamber: return .mediumChamber
        case .largeHall2: return .largeHall2
        case .cathedral: return .cathedral
        }
    }
}

public struct EnvironmentPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var roomType: ReverbRoomType
    public var wetDryMix: Float
    public var roomEQFrequency: Float
    public var roomEQGainDB: Float
    public var roomEQBandwidth: Float

    public var isBuiltIn: Bool = false
    public var fileURL: URL? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, roomType, wetDryMix, roomEQFrequency, roomEQGainDB, roomEQBandwidth
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        roomType: ReverbRoomType = .largeHall2,
        wetDryMix: Float = 25.0,
        roomEQFrequency: Float = 1200.0,
        roomEQGainDB: Float = 0.0,
        roomEQBandwidth: Float = 1.2,
        isBuiltIn: Bool = false,
        fileURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.roomType = roomType
        self.wetDryMix = wetDryMix
        self.roomEQFrequency = roomEQFrequency
        self.roomEQGainDB = roomEQGainDB
        self.roomEQBandwidth = roomEQBandwidth
        self.isBuiltIn = isBuiltIn
        self.fileURL = fileURL
    }
}

// MARK: - Master FX Preset (.fx.json)

public struct MasterFXPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Low shelf (~120 Hz) gain in dB (-6...+6)
    public var warmthDB: Float
    /// High shelf (~4.5 kHz) gain in dB (-6...+6)
    public var brightnessDB: Float
    /// Offset added to environment wetDryMix (-30...+30)
    public var reverbOffset: Float
    /// Output gain trim in dB (-12...+6)
    public var outputTrimDB: Float

    public var isBuiltIn: Bool = false
    public var fileURL: URL? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, warmthDB, brightnessDB, reverbOffset, outputTrimDB
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        warmthDB: Float = 0.0,
        brightnessDB: Float = 0.0,
        reverbOffset: Float = 0.0,
        outputTrimDB: Float = 0.0,
        isBuiltIn: Bool = false,
        fileURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.warmthDB = warmthDB
        self.brightnessDB = brightnessDB
        self.reverbOffset = reverbOffset
        self.outputTrimDB = outputTrimDB
        self.isBuiltIn = isBuiltIn
        self.fileURL = fileURL
    }
}

// MARK: - Visualizer Preset (.viz.json)

public struct VisualizerPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Built-in shader ID (`piano_cascade`, `light_ribbons`, `reactive_mesh`, `audio_tunnel`,
    /// `polar_spectrum`, `particle_dance`, `ambient_smoke`) or custom `.metal` filename stem.
    public var shaderID: String
    public var usesFeedback: Bool
    public var primaryColor: String
    public var secondaryColor: String
    public var accentColor: String
    public var feedbackDecay: Float
    public var motionSpeed: Float
    public var audioSensitivity: Float
    public var midiSensitivity: Float
    public var sustainGlow: Float

    public var isBuiltIn: Bool = false
    public var fileURL: URL? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, shaderID, usesFeedback, primaryColor, secondaryColor, accentColor
        case feedbackDecay, motionSpeed, audioSensitivity, midiSensitivity, sustainGlow
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        shaderID: String = "piano_cascade",
        usesFeedback: Bool = true,
        primaryColor: String = "#4DA3FF",
        secondaryColor: String = "#9C6BFF",
        accentColor: String = "#FFE082",
        feedbackDecay: Float = 0.85,
        motionSpeed: Float = 1.0,
        audioSensitivity: Float = 1.0,
        midiSensitivity: Float = 1.0,
        sustainGlow: Float = 0.9,
        isBuiltIn: Bool = false,
        fileURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.shaderID = shaderID
        self.usesFeedback = usesFeedback
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.accentColor = accentColor
        self.feedbackDecay = feedbackDecay
        self.motionSpeed = motionSpeed
        self.audioSensitivity = audioSensitivity
        self.midiSensitivity = midiSensitivity
        self.sustainGlow = sustainGlow
        self.isBuiltIn = isBuiltIn
        self.fileURL = fileURL
    }

    public static let builtInShaderIDs: [(id: String, label: String)] = [
        ("piano_cascade", "Piano Cascade"),
        ("spiral_vortex", "Spiral Dot Vortex"),
        ("emerald_wave", "Emerald Wave Points"),
        ("pastel_bokeh", "Pastel Bokeh Dance"),
        ("pastel_fur_sphere", "Pastel Fur Sphere"),
        ("studio_oscilloscope", "Studio Oscilloscope"),
        ("radial_spectrum", "Radial Segmented Spectrum"),
    ]
}

// MARK: - Hex Color Conversion Helper

public enum HexColorParser {
    public static func simd3(from hex: String) -> SIMD3<Float> {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else {
            return SIMD3<Float>(0.3, 0.65, 1.0)
        }
        let r = Float((val >> 16) & 0xFF) / 255.0
        let g = Float((val >> 8) & 0xFF) / 255.0
        let b = Float(val & 0xFF) / 255.0
        return SIMD3<Float>(r, g, b)
    }

    public static func hex(from rgb: SIMD3<Float>) -> String {
        let r = max(0, min(255, Int(round(rgb.x * 255.0))))
        let g = max(0, min(255, Int(round(rgb.y * 255.0))))
        let b = max(0, min(255, Int(round(rgb.z * 255.0))))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - Curated SoundFont Catalog (GitHub Releases)

public struct SoundFontCatalog: Codable, Sendable {
    public let version: Int
    public let entries: [SoundFontCatalogEntry]
}

public struct SoundFontCatalogEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let description: String
    public let license: String
    public let author: String
    public let sizeBytes: Int64
    public let downloadURL: String
    public let sha256: String
    public let soundFontFile: String
    public let bankMSB: UInt8
    public let bankLSB: UInt8
    public let program: UInt8

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}
