import AVFoundation
import AudioToolbox
import Foundation
import os

/// Extensible synthesizer protocol decoupling MIDI scheduling from the underlying audio unit(s).
public protocol PianoSynthEngine: AnyObject {
    var outputNode: AVAudioNode { get }
    var isGMModeEnabled: Bool { get }
    func attach(to engine: AVAudioEngine)
    func loadPianoSoundFont(url: URL, bankMSB: UInt8, bankLSB: UInt8, program: UInt8) throws
    func setGMMode(_ enabled: Bool, engine: AVAudioEngine) throws
    func scheduleMIDIEvent(atSampleTime sampleTime: AUEventSampleTime, status: UInt8, data1: UInt8, data2: UInt8)
    func flushAllNotes()
}

/// Concrete synthesizer backed by `AVAudioUnitSampler`.
/// - Solo Piano Mode (default): routes all melodic channels to the active piano sampler,
///   strips Program Change messages, and mutes GM percussion (channel 9 / 1-based Ch. 10).
/// - Full GM Mode: lazily creates and attaches a secondary GM sampler only when enabled.
public final class AVSamplerSynthEngine: PianoSynthEngine {
    private let synthMixer = AVAudioMixerNode()
    private let pianoSampler = AVAudioUnitSampler()
    private var gmSampler: AVAudioUnitSampler?
    private weak var attachedEngine: AVAudioEngine?

    public private(set) var isGMModeEnabled: Bool = false
    private var currentPianoURL: URL?
    private var currentBankMSB: UInt8 = 121
    private var currentBankLSB: UInt8 = 0
    private var currentProgram: UInt8 = 0
    /// Tracks active GM Program per MIDI channel (0..15) so piano channels (Programs 0..7)
    /// always route through the user's selected Piano SoundFont even in Full GM mode.
    private var channelPrograms = [UInt8](repeating: 0, count: 16)
    private var stateLock = os_unfair_lock_s()
    private var isSwappingBank: Bool = false

    // Cached schedule blocks so the real-time scheduler performs zero Obj-C lookups in the hot loop.
    private var pianoScheduleBlock: AUScheduleMIDIEventBlock?
    private var gmScheduleBlock: AUScheduleMIDIEventBlock?

    /// Precomputed 128-entry velocity response curve (gamma = 0.72) that lifts delicate `pp`/`p` notes
    /// out of `AVAudioUnitSampler`'s steep -96 dB concave attenuation curve while preserving full
    /// `pp`..`ff` dynamic contrast and multi-layer SF2 velocity zones (e.g., Steinway Model D).
    public static let pianoVelocityLUT: [UInt8] = {
        var lut = [UInt8](repeating: 0, count: 128)
        for v in 1..<128 {
            let norm = Double(v) / 127.0
            let lifted = pow(norm, 0.72) * 127.0
            lut[v] = UInt8(max(1, min(127, Int(lifted.rounded()))))
        }
        return lut
    }()

    private static let systemGMDLSURL = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    public var outputNode: AVAudioNode { synthMixer }

    public init() {}

    public func attach(to engine: AVAudioEngine) {
        attachedEngine = engine
        if pianoSampler.engine == nil {
            engine.attach(pianoSampler)
        }
        if synthMixer.engine == nil {
            engine.attach(synthMixer)
        }
        engine.connect(pianoSampler, to: synthMixer, format: nil)
        pianoScheduleBlock = pianoSampler.auAudioUnit.scheduleMIDIEventBlock
    }

    /// Prevents any MIDI events from reaching `AUSampler` and bypasses its render pass
    /// while a SoundFont bank is being swapped on a background queue.
    public func beginBankSwap() {
        os_unfair_lock_lock(&stateLock)
        isSwappingBank = true
        os_unfair_lock_unlock(&stateLock)
        flushAllNotes()
        pianoSampler.auAudioUnit.shouldBypassEffect = true
    }

    public func endBankSwap() {
        pianoSampler.auAudioUnit.shouldBypassEffect = false
        os_unfair_lock_lock(&stateLock)
        pianoScheduleBlock = pianoSampler.auAudioUnit.scheduleMIDIEventBlock
        isSwappingBank = false
        os_unfair_lock_unlock(&stateLock)
    }

    public func loadPianoSoundFont(url: URL, bankMSB: UInt8 = 121, bankLSB: UInt8 = 0, program: UInt8 = 0) throws {
        // Ensure sampler is bypassed & quiet before mutating its internal SoundFont zone table
        let wasBypassed = pianoSampler.auAudioUnit.shouldBypassEffect
        if !wasBypassed { beginBankSwap() }
        defer {
            if !wasBypassed { endBankSwap() }
        }

        pianoSampler.reset()

        do {
            try pianoSampler.loadSoundBankInstrument(
                at: url,
                program: program,
                bankMSB: bankMSB,
                bankLSB: bankLSB
            )
        } catch {
            // Fallback: some SF2 files use bankMSB 0 instead of kAUSampler_DefaultMelodicBankMSB (121).
            try pianoSampler.loadSoundBankInstrument(
                at: url,
                program: program,
                bankMSB: 0,
                bankLSB: 0
            )
        }

        currentPianoURL = url
        currentBankMSB = bankMSB
        currentBankLSB = bankLSB
        currentProgram = program
        os_unfair_lock_lock(&stateLock)
        pianoScheduleBlock = pianoSampler.auAudioUnit.scheduleMIDIEventBlock
        os_unfair_lock_unlock(&stateLock)
    }

    public func setGMMode(_ enabled: Bool, engine: AVAudioEngine) throws {
        guard enabled != isGMModeEnabled else { return }
        beginBankSwap()
        defer { endBankSwap() }

        if enabled {
            let gm = AVAudioUnitSampler()
            engine.attach(gm)
            engine.connect(gm, to: synthMixer, format: nil)
            if FileManager.default.fileExists(atPath: Self.systemGMDLSURL.path) {
                try? gm.loadInstrument(at: Self.systemGMDLSURL)
            } else if let pianoURL = currentPianoURL {
                try? gm.loadInstrument(at: pianoURL)
            }
            os_unfair_lock_lock(&stateLock)
            gmSampler = gm
            gmScheduleBlock = gm.auAudioUnit.scheduleMIDIEventBlock
            isGMModeEnabled = true
            os_unfair_lock_unlock(&stateLock)
        } else {
            os_unfair_lock_lock(&stateLock)
            let oldGM = gmSampler
            gmSampler = nil
            gmScheduleBlock = nil
            isGMModeEnabled = false
            os_unfair_lock_unlock(&stateLock)
            if let gm = oldGM {
                gm.auAudioUnit.shouldBypassEffect = true
                gm.reset()
                engine.disconnectNodeOutput(gm)
                engine.detach(gm)
            }
        }
    }

    /// Real-time safe MIDI dispatch. Zero heap allocations.
    /// Safely drops events while a SoundFont bank swap is in progress so CoreAudio IOThread never races with `loadSoundBankInstrument`.
    @inline(__always)
    public func scheduleMIDIEvent(atSampleTime sampleTime: AUEventSampleTime, status: UInt8, data1: UInt8, data2: UInt8) {
        os_unfair_lock_lock(&stateLock)
        let swapping = isSwappingBank
        let pBlock = pianoScheduleBlock
        let gBlock = gmScheduleBlock
        let gmEnabled = isGMModeEnabled
        os_unfair_lock_unlock(&stateLock)
        guard !swapping else { return }

        let statusHigh = status & 0xF0
        let channel = status & 0x0F

        if !gmEnabled {
            // Solo Piano Mode:
            // 1. Mute GM percussion (0-based channel 9 == 1-based channel 10).
            if channel == 9 { return }
            // 2. Strip embedded Program Change messages.
            if statusHigh == 0xC0 { return }
            // 3. Route all melodic channels to pianoSampler on channel 0.
            let mappedStatus = statusHigh // channel 0
            // 4. Apply musical velocity lift on Note-On (vel > 0) so delicate pp/p notes remain audible
            //    on multi-layer classical SF2 banks (e.g., Steinway D, Bosendorfer 280 VC).
            let mappedData2: UInt8 = (statusHigh == 0x90 && data2 > 0)
                ? Self.pianoVelocityLUT[Int(data2 & 0x7F)]
                : data2
            guard let block = pBlock else { return }
            var bytes: (UInt8, UInt8, UInt8) = (mappedStatus, data1, mappedData2)
            withUnsafePointer(to: &bytes) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: 3) { bytePtr in
                    block(sampleTime, 0, 3, bytePtr)
                }
            }
        } else {
            // Full GM Mode:
            // Piano channels (non-percussion channels with GM Program 0..7) ALWAYS play through
            // the user's active Piano SoundFont; non-piano instruments & Ch. 10 percussion use gmSampler.
            let chIdx = Int(channel)
            if statusHigh == 0xC0 {
                channelPrograms[chIdx] = data1
                if let gmBlock = gBlock {
                    var bytes: (UInt8, UInt8, UInt8) = (status, data1, 0)
                    withUnsafePointer(to: &bytes) { ptr in
                        ptr.withMemoryRebound(to: UInt8.self, capacity: 3) { bytePtr in
                            gmBlock(sampleTime, 0, 2, bytePtr)
                        }
                    }
                }
                return
            }

            let isPianoChannel = (channel != 9) && (channelPrograms[chIdx] <= 7)
            if isPianoChannel, let pianoBlock = pBlock {
                let mappedStatus = statusHigh // pianoSampler channel 0
                let mappedData2: UInt8 = (statusHigh == 0x90 && data2 > 0)
                    ? Self.pianoVelocityLUT[Int(data2 & 0x7F)]
                    : data2
                var bytes: (UInt8, UInt8, UInt8) = (mappedStatus, data1, mappedData2)
                withUnsafePointer(to: &bytes) { ptr in
                    ptr.withMemoryRebound(to: UInt8.self, capacity: 3) { bytePtr in
                        pianoBlock(sampleTime, 0, 3, bytePtr)
                    }
                }
            } else {
                let targetBlock = gBlock ?? pBlock
                guard let block = targetBlock else { return }
                let length = (statusHigh == 0xD0) ? 2 : 3
                var bytes: (UInt8, UInt8, UInt8) = (status, data1, data2)
                withUnsafePointer(to: &bytes) { ptr in
                    ptr.withMemoryRebound(to: UInt8.self, capacity: 3) { bytePtr in
                        block(sampleTime, 0, length, bytePtr)
                    }
                }
            }
        }
    }

    public func flushAllNotes() {
        for i in 0..<16 { channelPrograms[i] = 0 }
        // Send CC 64 = 0 (Sustain Off), CC 123 = 0 (All Notes Off), CC 120 = 0 (All Sound Off)
        if let block = pianoScheduleBlock {
            sendFlush(to: block, channel: 0)
        }
        if let gmBlock = gmScheduleBlock {
            for ch: UInt8 in 0..<16 {
                sendFlush(to: gmBlock, channel: ch)
            }
        }
    }

    private func sendFlush(to block: AUScheduleMIDIEventBlock, channel: UInt8) {
        let ccStatus: UInt8 = 0xB0 | (channel & 0x0F)
        let messages: [(UInt8, UInt8, UInt8)] = [
            (ccStatus, 64, 0),   // Sustain pedal off
            (ccStatus, 123, 0),  // All notes off
            (ccStatus, 120, 0),  // All sound off
        ]
        for msg in messages {
            var bytes = msg
            withUnsafePointer(to: &bytes) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: 3) { bytePtr in
                    block(AUEventSampleTimeImmediate, 0, 3, bytePtr)
                }
            }
        }
    }
}
