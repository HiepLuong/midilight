import AppKit
import Foundation
import Observation
import os

/// Root `@Observable` application state coordinating real-time audio/MIDI,
/// modular presets, playlists, Metal visualization, and macOS media controls.
@Observable
@MainActor
public final class AppCoordinator {
    // Subsystems
    public let assetRegistry: AssetRegistry
    public let soundFontManager: SoundFontManager
    public let playlistStore: PlaylistStore
    @ObservationIgnored public let audioEngine: AudioEngineManager
    @ObservationIgnored public let scheduler: MIDIPlaybackScheduler
    @ObservationIgnored public let midiState: MIDIStateBuffer
    @ObservationIgnored public let visualizerRenderer: MetalVisualizerRenderer?
    @ObservationIgnored private let nowPlaying = NowPlayingController()
    @ObservationIgnored private let logger = Logger(subsystem: "com.midilight.app", category: "Coordinator")

    // Active Presets
    public var activePiano: PianoPreset?
    public var activeEnvironment: EnvironmentPreset
    public var activeMasterFX: MasterFXPreset
    public var activeVisualizer: VisualizerPreset

    // Playback State
    public var currentTrack: PlaylistTrack?
    public var currentTrackData: MIDITrackData?
    public var isPlaying: Bool = false
    public var currentTime: Double = 0.0
    public var duration: Double = 0.0
    public var tempoScale: Double = 1.0
    public var isGMModeEnabled: Bool = false
    public var masterVolume: Float = 0.85
    public var isMuted: Bool = false
    public var isSwitchingPiano: Bool = false

    // UI State
    public var isVisualizerVisible: Bool = true
    public var isFullScreen: Bool = false
    public var isPlaylistExpanded: Bool = true
    public var isPresetStudioPresented: Bool = false
    public var isAboutPresented: Bool = false
    public var statusBannerMessage: String?

    @ObservationIgnored private var uiTimer: Timer?
    @ObservationIgnored private var bannerTask: Task<Void, Never>?

    public init() {
        let registry = AssetRegistry()
        self.assetRegistry = registry
        self.soundFontManager = SoundFontManager(registry: registry)
        self.playlistStore = PlaylistStore()

        let ringBuffer = AudioRingBuffer(capacity: 8192)
        let audio = AudioEngineManager(ringBuffer: ringBuffer)
        self.audioEngine = audio

        let midiBuf = MIDIStateBuffer()
        self.midiState = midiBuf

        let sched = MIDIPlaybackScheduler(synth: audio.synthEngine, audioManager: audio)
        self.scheduler = sched

        self.visualizerRenderer = MetalVisualizerRenderer(
            ringBuffer: ringBuffer,
            midiState: midiBuf,
            scheduler: sched,
            sampleRate: audio.sampleRate
        )

        self.activePiano = registry.pianos.first
        self.activeEnvironment = registry.environments.first ?? EnvironmentPreset(name: "Concert Hall")
        self.activeMasterFX = registry.masterFXPresets.first ?? MasterFXPreset(name: "Balanced Natural")
        self.activeVisualizer = registry.visualizers.first ?? VisualizerPreset(name: "Piano Cascade")

        wireCallbacks()
        bootAudioFastPath()
        setupMediaKeys()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pause()
                self?.audioEngine.stop()
            }
        }
    }

    private func wireCallbacks() {
        let midiBuf = self.midiState
        scheduler.onNoteOn = { pitch, velocity in
            midiBuf.noteOn(pitch: pitch, velocity: velocity)
        }
        scheduler.onNoteOff = { pitch in
            midiBuf.noteOff(pitch: pitch)
        }
        scheduler.onSustainChange = { val in
            midiBuf.setSustain(value: val)
        }
        scheduler.onTrackFinished = { [weak self] in
            Task { @MainActor in
                self?.handleTrackFinished()
            }
        }
    }

    /// Fast cold startup: only loads the single active default SoundFont and starts AVAudioEngine.
    private func bootAudioFastPath() {
        audioEngine.applyEnvironment(activeEnvironment)
        audioEngine.applyMasterFX(activeMasterFX)
        audioEngine.setMasterVolume(masterVolume)
        visualizerRenderer?.applyPreset(activeVisualizer, crossfade: false)

        do {
            try audioEngine.start()
            if let piano = activePiano {
                try audioEngine.loadPianoPresetSync(piano)
            }
        } catch {
            logger.error("Startup audio initialization failed: \(error.localizedDescription)")
            showBanner("Audio engine could not start: \(error.localizedDescription)")
        }
    }

    private func setupMediaKeys() {
        nowPlaying.configure(
            onPlay: { [weak self] in self?.play() },
            onPause: { [weak self] in self?.pause() },
            onTogglePlayPause: { [weak self] in self?.togglePlayPause() },
            onNext: { [weak self] in self?.nextTrack() },
            onPrevious: { [weak self] in self?.previousTrack() },
            onSeek: { [weak self] time in self?.seek(to: time) }
        )
    }

    // MARK: - Playback Controls

    public func playTrack(_ track: PlaylistTrack) {
        guard let resolved = playlistStore.resolveURL(for: track) else {
            showBanner("Could not locate '\(track.title)'. The file may have been moved or deleted.")
            return
        }
        defer {
            if resolved.isSecurityScoped {
                resolved.url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let parsed = try MIDIFileParser.parse(url: resolved.url)
            currentTrack = track
            currentTrackData = parsed
            duration = parsed.duration
            currentTime = 0.0
            midiState.reset()
            scheduler.load(track: parsed)
            scheduler.setTempoScale(tempoScale)
            play()
        } catch {
            showBanner(error.localizedDescription)
        }
    }

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func play() {
        if currentTrackData == nil {
            if let first = playlistStore.selectedPlaylist.tracks.first {
                playTrack(first)
                return
            } else {
                showBanner("Drop a .mid file onto the window to start listening.")
                return
            }
        }
        do {
            if !audioEngine.isRunning {
                try audioEngine.start()
            }
            scheduler.play()
            isPlaying = true
            visualizerRenderer?.setPlaybackActive(true)
            startUITimer()
            syncNowPlaying()
        } catch {
            showBanner("Playback failed: \(error.localizedDescription)")
        }
    }

    public func pause() {
        scheduler.pause()
        isPlaying = false
        visualizerRenderer?.setPlaybackActive(false)
        stopUITimer()
        syncNowPlaying()
    }

    public func seek(to time: Double) {
        let clamped = max(0.0, min(time, duration))
        currentTime = clamped
        scheduler.seek(to: clamped)
        visualizerRenderer?.requestRedraw(frames: 4)
        syncNowPlaying()
    }

    public func seekRelative(delta: Double) {
        guard currentTrackData != nil else { return }
        seek(to: currentTime + delta)
    }

    public func nextTrack() {
        guard let next = playlistStore.nextTrack(after: currentTrack?.id, manualSkip: true) else { return }
        playTrack(next)
    }

    public func previousTrack() {
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard let prev = playlistStore.previousTrack(before: currentTrack?.id) else { return }
        playTrack(prev)
    }

    private func handleTrackFinished() {
        if let next = playlistStore.nextTrack(after: currentTrack?.id, manualSkip: false) {
            playTrack(next)
        } else {
            isPlaying = false
            currentTime = duration
            visualizerRenderer?.setPlaybackActive(false)
            stopUITimer()
            syncNowPlaying()
        }
    }

    public func setTempoScale(_ scale: Double) {
        tempoScale = max(0.5, min(1.5, scale))
        scheduler.setTempoScale(tempoScale)
        syncNowPlaying()
    }

    public func toggleGMMode() {
        let newValue = !isGMModeEnabled
        do {
            try audioEngine.setGMMode(newValue)
            isGMModeEnabled = newValue
            if isPlaying {
                // Reapply current program changes cleanly
                scheduler.seek(to: scheduler.currentTime())
            }
        } catch {
            showBanner("Could not switch synth mode: \(error.localizedDescription)")
        }
    }

    public func setMasterVolume(_ value: Float) {
        masterVolume = max(0.0, min(1.0, value))
        if isMuted && masterVolume > 0 {
            isMuted = false
            audioEngine.setMuted(false)
        }
        audioEngine.setMasterVolume(masterVolume)
    }

    public func toggleMute() {
        isMuted.toggle()
        audioEngine.setMuted(isMuted)
    }

    // MARK: - Modular Preset Switching

    public func uninstallPiano(_ preset: PianoPreset) {
        guard !preset.isBuiltIn else { return }
        let wasActive = (activePiano?.id == preset.id)
        do {
            try assetRegistry.uninstallPiano(preset)
            soundFontManager.refreshInstalledStates()
            if wasActive, let fallback = assetRegistry.pianos.first {
                selectPiano(fallback)
            }
            showBanner("Uninstalled '\(preset.name)'.")
        } catch {
            showBanner("Uninstall failed: \(error.localizedDescription)")
        }
    }

    public func selectPiano(_ preset: PianoPreset) {
        guard preset.id != activePiano?.id else { return }
        activePiano = preset
        isSwitchingPiano = true
        audioEngine.loadPianoPreset(preset) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isSwitchingPiano = false
                if case .failure(let err) = result {
                    self.showBanner("Failed to load '\(preset.name)': \(err.localizedDescription)")
                } else {
                    self.syncNowPlaying()
                }
            }
        }
    }

    public func selectEnvironment(_ preset: EnvironmentPreset) {
        activeEnvironment = preset
        audioEngine.applyEnvironment(preset)
    }

    public func selectMasterFX(_ preset: MasterFXPreset) {
        activeMasterFX = preset
        audioEngine.applyMasterFX(preset)
    }

    public func selectVisualizer(_ preset: VisualizerPreset, crossfade: Bool = true) {
        activeVisualizer = preset
        visualizerRenderer?.applyPreset(preset, crossfade: crossfade)
    }

    public func toggleVisualizerVisibility() {
        isVisualizerVisible.toggle()
        visualizerRenderer?.setWindowOccluded(!isVisualizerVisible)
        if !isVisualizerVisible && !isPlaylistExpanded {
            isPlaylistExpanded = true
        }
    }

    public func selectVisualizerByIndex(_ oneBasedIndex: Int) {
        let idx = oneBasedIndex - 1
        guard idx >= 0 && idx < assetRegistry.visualizers.count else { return }
        selectVisualizer(assetRegistry.visualizers[idx], crossfade: true)
    }

    // MARK: - Universal File & Folder Drop Handler

    public func handleDroppedURLs(_ urls: [URL], autoPlayFirstMIDI: Bool = true) {
        var midiURLs: [URL] = []
        var assetURLs: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            let lower = url.lastPathComponent.lowercased()
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                midiURLs.append(url)
            } else if lower.hasSuffix(".mid") || lower.hasSuffix(".midi") {
                midiURLs.append(url)
            } else {
                assetURLs.append(url)
            }
        }

        if !midiURLs.isEmpty {
            let added = playlistStore.addMIDIURLs(midiURLs)
            if added.isEmpty {
                showBanner("No valid .mid / .midi files found.")
            } else if autoPlayFirstMIDI && (!isPlaying || currentTrack == nil), let first = added.first {
                playTrack(first)
            }
        }

        for assetURL in assetURLs {
            do {
                let result = try assetRegistry.importFile(at: assetURL)
                switch result {
                case .piano(let p):
                    selectPiano(p)
                    showBanner("Imported Piano: \(p.name)")
                case .environment(let e):
                    selectEnvironment(e)
                    showBanner("Imported Environment: \(e.name)")
                case .masterFX(let fx):
                    selectMasterFX(fx)
                    showBanner("Imported Master FX: \(fx.name)")
                case .visualizer(let v):
                    selectVisualizer(v)
                    showBanner("Imported Visualizer: \(v.name)")
                case .customShader(let id, _):
                    var viz = activeVisualizer
                    viz.shaderID = id
                    selectVisualizer(viz)
                    showBanner("Compiled & loaded custom shader: \(id)")
                }
            } catch {
                showBanner(error.localizedDescription)
            }
        }
    }

    // MARK: - Timers & Status Banner

    private func startUITimer() {
        stopUITimer()
        // 15 Hz UI scrubber refresh keeps main-thread CPU negligible
        uiTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.currentTime = min(self.duration, self.scheduler.currentTime())
            }
        }
    }

    private func stopUITimer() {
        uiTimer?.invalidate()
        uiTimer = nil
    }

    private func syncNowPlaying() {
        guard let track = currentTrack else {
            nowPlaying.clear()
            return
        }
        nowPlaying.updateNowPlaying(
            title: track.title,
            artist: activePiano?.name ?? "Midilight Piano",
            duration: duration,
            elapsed: currentTime,
            isPlaying: isPlaying,
            rate: tempoScale
        )
    }

    public func showBanner(_ message: String) {
        statusBannerMessage = message
        bannerTask?.cancel()
        bannerTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.0))
            if !Task.isCancelled {
                statusBannerMessage = nil
            }
        }
    }
}
