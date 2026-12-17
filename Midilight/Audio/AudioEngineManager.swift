import AVFoundation
import Foundation
import os

/// Owns the single `AVAudioEngine` signal graph:
/// SynthEngine -> AVAudioUnitEQ (4-band) -> AVAudioUnitReverb -> MasterMixer (Tap) -> mainMixerNode -> outputNode.
public final class AudioEngineManager: @unchecked Sendable {
    public let engine = AVAudioEngine()
    public let synthEngine: AVSamplerSynthEngine
    public let eqNode = AVAudioUnitEQ(numberOfBands: 6)
    public let reverbNode = AVAudioUnitReverb()
    public let masterMixer = AVAudioMixerNode()
    public let ringBuffer: AudioRingBuffer

    private let loadQueue = DispatchQueue(label: "com.midilight.soundfont.load", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.midilight.app", category: "AudioEngine")

    private var currentEnvironment: EnvironmentPreset = EnvironmentPreset(name: "Studio Warm Chamber")
    private var currentFX: MasterFXPreset = MasterFXPreset(name: "Studio Production")
    private var lastAppliedRoomType: ReverbRoomType?
    private var masterVolume: Float = 0.85
    private var isMuted: Bool = false
    private var pianoGainDB: Float = 0.0
    private var isTapInstalled: Bool = false
    private var configChangeObserver: NSObjectProtocol?

    public private(set) var sampleRate: Double = 44100.0
    public private(set) var isRunning: Bool = false

    public init(ringBuffer: AudioRingBuffer = AudioRingBuffer(capacity: 8192)) {
        self.ringBuffer = ringBuffer
        self.synthEngine = AVSamplerSynthEngine()
        configureEQBands()
        buildGraph()
        observeConfigurationChanges()
    }

    deinit {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        removeTapIfNeeded()
        engine.stop()
    }

    private func configureEQBands() {
        // Band 0: Fixed High-Pass (~28 Hz) — Sub-rumble filter
        let highPass = eqNode.bands[0]
        highPass.filterType = .highPass
        highPass.frequency = 28.0
        highPass.bypass = false

        // Band 1: Low Shelf (~165 Hz) — Master FX Warmth (rich piano body)
        let lowShelf = eqNode.bands[1]
        lowShelf.filterType = .lowShelf
        lowShelf.frequency = 165.0
        lowShelf.gain = 0.0
        lowShelf.bypass = false

        // Band 2: Low-Mid Clarity Bell (~420 Hz) — Sculpts studio clarity vs warm felt intimacy
        let lowMid = eqNode.bands[2]
        lowMid.filterType = .parametric
        lowMid.frequency = 420.0
        lowMid.bandwidth = 1.1
        lowMid.gain = 0.0
        lowMid.bypass = false

        // Band 3: Mid-Bell — Environment Room Tonal & Distance Shaping
        let midBell = eqNode.bands[3]
        midBell.filterType = .parametric
        midBell.frequency = 1000.0
        midBell.bandwidth = 1.2
        midBell.gain = 0.0
        midBell.bypass = false

        // Band 4: Presence Bell (~2.6 kHz) — Hammer attack & close-mic proximity vs soft felt damper
        let presence = eqNode.bands[4]
        presence.filterType = .parametric
        presence.frequency = 2600.0
        presence.bandwidth = 1.3
        presence.gain = 0.0
        presence.bypass = false

        // Band 5: High Shelf (~6.0 kHz) — Concert air & upper harmonic shimmer
        let highShelf = eqNode.bands[5]
        highShelf.filterType = .highShelf
        highShelf.frequency = 6000.0
        highShelf.gain = 0.0
        highShelf.bypass = false
    }

    private func buildGraph() {
        synthEngine.attach(to: engine)
        engine.attach(eqNode)
        engine.attach(reverbNode)
        engine.attach(masterMixer)

        engine.connect(synthEngine.outputNode, to: eqNode, format: nil)
        engine.connect(eqNode, to: reverbNode, format: nil)
        engine.connect(reverbNode, to: masterMixer, format: nil)
        engine.connect(masterMixer, to: engine.mainMixerNode, format: nil)

        applyEnvironmentAndFX()
        updateMasterGain()
    }

    public func start() throws {
        guard !engine.isRunning else { return }
        engine.prepare()
        try engine.start()
        sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        if sampleRate <= 0 { sampleRate = 44100.0 }
        installTapIfNeeded()
        isRunning = true
    }

    public func stop() {
        removeTapIfNeeded()
        engine.stop()
        isRunning = false
    }

    private func installTapIfNeeded() {
        guard !isTapInstalled else { return }
        let ring = self.ringBuffer
        masterMixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0, let channelData = buffer.floatChannelData else { return }
            let left = channelData[0]
            let right = buffer.format.channelCount > 1 ? channelData[1] : nil
            ring.write(left: left, right: right, frameCount: frameCount)
        }
        isTapInstalled = true
    }

    private func removeTapIfNeeded() {
        guard isTapInstalled else { return }
        masterMixer.removeTap(onBus: 0)
        isTapInstalled = false
    }

    private func observeConfigurationChanges() {
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.logger.info("Audio hardware configuration changed; recovering engine.")
            self.removeTapIfNeeded()
            do {
                if !self.engine.isRunning {
                    try self.engine.start()
                }
                self.sampleRate = self.engine.outputNode.outputFormat(forBus: 0).sampleRate
                if self.sampleRate <= 0 { self.sampleRate = 44100.0 }
                self.installTapIfNeeded()
                self.isRunning = true
            } catch {
                self.logger.error("Failed to restart audio engine after hardware change: \(error.localizedDescription)")
                self.isRunning = false
            }
        }
    }

    // MARK: - Piano Hot-Swap (Click-Free 15ms Fade)

    public func loadPianoPreset(_ preset: PianoPreset, completion: (@Sendable (Result<Void, Error>) -> Void)? = nil) {
        guard let url = preset.soundFontURL else {
            completion?(.failure(NSError(domain: "Midilight.Audio", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing SoundFont file for \(preset.name)."])))
            return
        }

        let targetVolume = isMuted ? 0.0 : effectiveLinearGain()
        // 1. Fade down over ~15ms, then bypass sampler & wait one IO buffer (~20ms)
        //    so CoreAudio IOThread is guaranteed outside AUSampler before loading the new SoundFont.
        fadeMasterVolume(from: masterMixer.outputVolume, to: 0.0, durationMs: 15) { [weak self] in
            guard let self else { return }
            self.synthEngine.beginBankSwap()
            self.loadQueue.asyncAfter(deadline: .now() + .milliseconds(25)) {
                do {
                    try self.synthEngine.loadPianoSoundFont(
                        url: url,
                        bankMSB: preset.bankMSB,
                        bankLSB: preset.bankLSB,
                        program: preset.program
                    )
                    self.pianoGainDB = preset.gainDB
                    self.synthEngine.endBankSwap()
                    let restoredGain = self.isMuted ? 0.0 : self.effectiveLinearGain()
                    DispatchQueue.main.async {
                        self.fadeMasterVolume(from: 0.0, to: restoredGain > 0 ? restoredGain : targetVolume, durationMs: 15) {
                            completion?(.success(()))
                        }
                    }
                } catch {
                    self.synthEngine.endBankSwap()
                    DispatchQueue.main.async {
                        self.masterMixer.outputVolume = targetVolume
                        completion?(.failure(error))
                    }
                }
            }
        }
    }

    /// Synchronous initial load for cold startup (fast path for bundled default SoundFont).
    public func loadPianoPresetSync(_ preset: PianoPreset) throws {
        guard let url = preset.soundFontURL else {
            throw NSError(domain: "Midilight.Audio", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing SoundFont URL."])
        }
        try synthEngine.loadPianoSoundFont(
            url: url,
            bankMSB: preset.bankMSB,
            bankLSB: preset.bankLSB,
            program: preset.program
        )
        pianoGainDB = preset.gainDB
        updateMasterGain()
    }

    // MARK: - Solo Piano / GM Mode Toggle

    public func setGMMode(_ enabled: Bool) throws {
        try synthEngine.setGMMode(enabled, engine: engine)
        if !engine.isRunning {
            try start()
        }
    }

    // MARK: - Environment & Master FX Live Updates

    public func applyEnvironment(_ env: EnvironmentPreset) {
        currentEnvironment = env
        applyEnvironmentAndFX()
    }

    public func applyMasterFX(_ fx: MasterFXPreset) {
        currentFX = fx
        applyEnvironmentAndFX()
    }

    private func applyEnvironmentAndFX() {
        // Reverb: only reload factory preset when room space changes so tails stay smooth
        if lastAppliedRoomType != currentEnvironment.roomType {
            reverbNode.loadFactoryPreset(currentEnvironment.roomType.avPreset)
            lastAppliedRoomType = currentEnvironment.roomType
        }
        let combinedWet = max(0.0, min(100.0, currentEnvironment.wetDryMix + currentFX.reverbOffset))
        reverbNode.wetDryMix = combinedWet

        let warmth = max(-10.0, min(10.0, currentFX.warmthDB))
        let bright = max(-10.0, min(10.0, currentFX.brightnessDB))

        // Band 1 (165 Hz Warmth) & Band 2 (420 Hz Low-Mid clarity/velvet balance)
        eqNode.bands[1].gain = warmth
        eqNode.bands[2].gain = warmth > 3.0 ? (warmth * 0.35) : (bright > 3.0 ? -2.2 : -0.6)

        // Band 3 (Environment Room Resonance / Distance Shaping)
        eqNode.bands[3].frequency = max(200.0, min(6000.0, currentEnvironment.roomEQFrequency))
        eqNode.bands[3].gain = max(-10.0, min(10.0, currentEnvironment.roomEQGainDB))
        eqNode.bands[3].bandwidth = max(0.3, min(3.0, currentEnvironment.roomEQBandwidth))

        // Band 4 (2.6 kHz Presence / Hammer Attack) & Band 5 (6.0 kHz Air / Sparkle)
        // Larger/wetter rooms naturally soften high-frequency directness for authentic acoustic distance
        let roomDistanceRollOff: Float = (combinedWet > 45.0) ? -((combinedWet - 45.0) / 55.0) * 3.5 : 0.0
        eqNode.bands[4].gain = max(-10.0, min(10.0, bright * 0.72 + roomDistanceRollOff))
        eqNode.bands[5].gain = max(-10.0, min(10.0, bright * 1.05 + roomDistanceRollOff * 0.7))

        updateMasterGain()
    }

    // MARK: - Master Volume & Mute

    public func setMasterVolume(_ volume: Float) {
        masterVolume = max(0.0, min(1.0, volume))
        updateMasterGain()
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        updateMasterGain()
    }

    private func effectiveLinearGain() -> Float {
        // Auto-compensate perceived loudness across Environment changes:
        // AVAudioUnitReverb attenuates the dry path as wetDryMix increases, and roomEQ shifts mid-band loudness.
        let combinedWet = max(0.0, min(100.0, currentEnvironment.wetDryMix + currentFX.reverbOffset))
        let wetCompDB = (combinedWet / 100.0) * 4.2
        let roomEQCompDB = -currentEnvironment.roomEQGainDB * 0.35
        let totalDB = currentFX.outputTrimDB + pianoGainDB + wetCompDB + roomEQCompDB
        let trimLinear = powf(10.0, totalDB / 20.0)
        return max(0.0, min(2.5, masterVolume * trimLinear))
    }

    private func updateMasterGain() {
        masterMixer.outputVolume = isMuted ? 0.0 : effectiveLinearGain()
    }

    private func fadeMasterVolume(from startVal: Float, to endVal: Float, durationMs: Int, completion: @escaping () -> Void) {
        let steps = 5
        let stepInterval = Double(durationMs) / Double(steps) / 1000.0
        for step in 1...steps {
            let t = Float(step) / Float(steps)
            let val = startVal + (endVal - startVal) * t
            DispatchQueue.main.asyncAfter(deadline: .now() + stepInterval * Double(step)) { [weak self] in
                self?.masterMixer.outputVolume = val
                if step == steps {
                    completion()
                }
            }
        }
    }
}
