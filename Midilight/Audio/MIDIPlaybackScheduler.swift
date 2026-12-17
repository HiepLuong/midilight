import AudioToolbox
import Foundation

/// High-priority lookahead MIDI scheduler feeding `PianoSynthEngine` with sample-accurate timestamps.
/// Supports 0.5x–1.5x tempo scaling without pitch shift, clean seeking with CC64 sustain reconstruction,
/// and zero-allocation live MIDI telemetry emission for the visualizer.
public final class MIDIPlaybackScheduler: @unchecked Sendable {

    public struct ScheduledNoteOff {
        public var endTime: Double
        public var pitch: UInt8
        public var channel: UInt8
    }

    private let synth: PianoSynthEngine
    private let audioManager: AudioEngineManager
    private let queue = DispatchQueue(label: "com.midilight.midi.scheduler", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    // Track state (owned on `queue`)
    private var track: MIDITrackData?
    private var isPlayingFlag: Bool = false
    private var tempoScale: Double = 1.0

    // Musical clock anchor: musicalTime = anchorMusicalTime + (now - anchorWallTime) * tempoScale
    private var anchorMusicalTime: Double = 0.0
    private var anchorWallTime: Double = 0.0
    private var scheduledHorizon: Double = 0.0

    // Indices into sorted track arrays
    private var nextNoteIndex: Int = 0
    private var nextSustainIndex: Int = 0
    private var nextProgramIndex: Int = 0

    // Pre-allocated active note-off ring/pool (avoids heap churn in hot loop)
    private var pendingNoteOffs: [ScheduledNoteOff] = []

    // Scheduling parameters: 6ms cadence, 40ms lookahead
    private let tickIntervalMs: Int = 6
    private let lookaheadSeconds: Double = 0.040

    // Callbacks (must be real-time safe when invoked from scheduler queue)
    public var onNoteOn: ((_ pitch: UInt8, _ velocity: UInt8) -> Void)?
    public var onNoteOff: ((_ pitch: UInt8) -> Void)?
    public var onSustainChange: ((_ value: UInt8) -> Void)?
    public var onTrackFinished: (() -> Void)?

    public init(synth: PianoSynthEngine, audioManager: AudioEngineManager) {
        self.synth = synth
        self.audioManager = audioManager
        self.pendingNoteOffs.reserveCapacity(128)
    }

    deinit {
        stopTimer()
    }

    // MARK: - Public Controls

    public func load(track: MIDITrackData) {
        queue.sync {
            self.stopTimer()
            self.isPlayingFlag = false
            self.synth.flushAllNotes()
            self.track = track
            self.anchorMusicalTime = 0.0
            self.anchorWallTime = CFAbsoluteTimeGetCurrent()
            self.scheduledHorizon = 0.0
            self.nextNoteIndex = 0
            self.nextSustainIndex = 0
            self.nextProgramIndex = 0
            self.pendingNoteOffs.removeAll(keepingCapacity: true)
            self.onSustainChange?(0)
        }
    }

    public func play() {
        queue.async {
            guard self.track != nil, !self.isPlayingFlag else { return }
            self.isPlayingFlag = true
            self.anchorWallTime = CFAbsoluteTimeGetCurrent()
            self.scheduledHorizon = self.anchorMusicalTime
            self.reapplyStateAtCurrentTime()
            self.startTimer()
        }
    }

    public func pause() {
        queue.async {
            guard self.isPlayingFlag else { return }
            self.anchorMusicalTime = self.currentMusicalTimeLocked()
            self.isPlayingFlag = false
            self.stopTimer()
            self.pendingNoteOffs.removeAll(keepingCapacity: true)
            self.synth.flushAllNotes()
            self.onSustainChange?(0)
        }
    }

    public func stop() {
        queue.async {
            self.isPlayingFlag = false
            self.stopTimer()
            self.anchorMusicalTime = 0.0
            self.anchorWallTime = CFAbsoluteTimeGetCurrent()
            self.scheduledHorizon = 0.0
            self.nextNoteIndex = 0
            self.nextSustainIndex = 0
            self.nextProgramIndex = 0
            self.pendingNoteOffs.removeAll(keepingCapacity: true)
            self.synth.flushAllNotes()
            self.onSustainChange?(0)
        }
    }

    public func seek(to time: Double) {
        queue.async {
            guard let track = self.track else { return }
            let clamped = max(0.0, min(time, track.duration))
            self.synth.flushAllNotes()
            self.pendingNoteOffs.removeAll(keepingCapacity: true)

            self.anchorMusicalTime = clamped
            self.anchorWallTime = CFAbsoluteTimeGetCurrent()
            self.scheduledHorizon = clamped

            self.nextNoteIndex = self.lowerBoundNotes(in: track.notes, time: clamped)
            self.nextSustainIndex = self.lowerBoundControls(in: track.sustainEvents, time: clamped)
            self.nextProgramIndex = self.lowerBoundPrograms(in: track.programChanges, time: clamped)

            if self.isPlayingFlag {
                self.reapplyStateAtCurrentTime()
            } else {
                let sustain = track.sustainValue(at: clamped)
                self.onSustainChange?(sustain)
            }
        }
    }

    public func setTempoScale(_ scale: Double) {
        let clamped = max(0.5, min(1.5, scale))
        queue.async {
            if self.isPlayingFlag {
                self.anchorMusicalTime = self.currentMusicalTimeLocked()
                self.anchorWallTime = CFAbsoluteTimeGetCurrent()
            }
            self.tempoScale = clamped
        }
    }

    public func currentTime() -> Double {
        queue.sync {
            currentMusicalTimeLocked()
        }
    }

    /// Snapshot of upcoming notes within `windowSeconds` (e.g., 3.0s) for Piano Cascade visualizer.
    /// Writes directly into a pre-allocated buffer with zero allocations.
    public func copyLookaheadNotes(
        windowSeconds: Double,
        maxCount: Int,
        into handler: (_ index: Int, _ startTimeOffset: Float, _ duration: Float, _ pitch: UInt8, _ velocity: UInt8, _ isBlackKey: Bool) -> Void
    ) -> Int {
        queue.sync {
            guard let track = self.track else { return 0 }
            let now = self.currentMusicalTimeLocked()
            let endWindow = now + windowSeconds
            // Start slightly before `now` so currently-held long notes still show their tails above the keyboard.
            let searchStart = max(0.0, now - 4.0)
            var idx = self.lowerBoundNotes(in: track.notes, time: searchStart)
            var count = 0
            let notes = track.notes
            let total = notes.count
            let isSolo = !self.synth.isGMModeEnabled

            while idx < total && count < maxCount {
                let n = notes[idx]
                if n.startTime > endWindow { break }
                if n.endTime >= now {
                    if !isSolo || n.channel != 9 {
                        handler(
                            count,
                            Float(n.startTime - now),
                            Float(n.duration),
                            n.pitch,
                            n.velocity,
                            n.isBlackKey
                        )
                        count += 1
                    }
                }
                idx += 1
            }
            return count
        }
    }

    // MARK: - Scheduler Hot Loop

    private func startTimer() {
        stopTimer()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(tickIntervalMs), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = t
        t.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    @inline(__always)
    private func currentMusicalTimeLocked() -> Double {
        guard isPlayingFlag else { return anchorMusicalTime }
        let elapsedWall = CFAbsoluteTimeGetCurrent() - anchorWallTime
        return anchorMusicalTime + elapsedWall * tempoScale
    }

    private func reapplyStateAtCurrentTime() {
        guard let track else { return }
        let now = anchorMusicalTime
        // Reconstruct active CC64 sustain pedal state
        let sustainVal = track.sustainValue(at: now)
        synth.scheduleMIDIEvent(atSampleTime: AUEventSampleTimeImmediate, status: 0xB0, data1: 64, data2: sustainVal)
        onSustainChange?(sustainVal)

        // Reconstruct latest Program Changes per channel for GM mode
        if synth.isGMModeEnabled {
            var lastProgram: [UInt8: UInt8] = [:]
            for i in 0..<nextProgramIndex {
                let pc = track.programChanges[i]
                lastProgram[pc.channel] = pc.program
            }
            for (ch, prog) in lastProgram {
                synth.scheduleMIDIEvent(atSampleTime: AUEventSampleTimeImmediate, status: 0xC0 | (ch & 0x0F), data1: prog, data2: 0)
            }
        }
    }

    private func tick() {
        guard isPlayingFlag, let track else { return }

        let nowMusical = currentMusicalTimeLocked()
        let lookaheadMusical = lookaheadSeconds * tempoScale
        let windowEnd = nowMusical + lookaheadMusical
        let sampleRate = audioManager.sampleRate

        // 1. Schedule Program Changes in [scheduledHorizon, windowEnd]
        while nextProgramIndex < track.programChanges.count {
            let pc = track.programChanges[nextProgramIndex]
            if pc.time > windowEnd { break }
            let offsetSamples = sampleOffset(eventMusicalTime: pc.time, nowMusical: nowMusical, sampleRate: sampleRate)
            synth.scheduleMIDIEvent(
                atSampleTime: AUEventSampleTimeImmediate + offsetSamples,
                status: 0xC0 | (pc.channel & 0x0F),
                data1: pc.program,
                data2: 0
            )
            nextProgramIndex += 1
        }

        // 2. Schedule CC64 Sustain Events in [scheduledHorizon, windowEnd]
        while nextSustainIndex < track.sustainEvents.count {
            let cc = track.sustainEvents[nextSustainIndex]
            if cc.time > windowEnd { break }
            let offsetSamples = sampleOffset(eventMusicalTime: cc.time, nowMusical: nowMusical, sampleRate: sampleRate)
            synth.scheduleMIDIEvent(
                atSampleTime: AUEventSampleTimeImmediate + offsetSamples,
                status: 0xB0 | (cc.channel & 0x0F),
                data1: 64,
                data2: cc.value
            )
            onSustainChange?(cc.value)
            nextSustainIndex += 1
        }

        // 3. Schedule pending Note Offs due within windowEnd
        var i = 0
        while i < pendingNoteOffs.count {
            let noteOff = pendingNoteOffs[i]
            if noteOff.endTime <= windowEnd {
                let offsetSamples = sampleOffset(eventMusicalTime: noteOff.endTime, nowMusical: nowMusical, sampleRate: sampleRate)
                synth.scheduleMIDIEvent(
                    atSampleTime: AUEventSampleTimeImmediate + offsetSamples,
                    status: 0x80 | (noteOff.channel & 0x0F),
                    data1: noteOff.pitch,
                    data2: 0
                )
                onNoteOff?(noteOff.pitch)
                // O(1) swap-remove avoids shifting
                let lastIdx = pendingNoteOffs.count - 1
                if i != lastIdx {
                    pendingNoteOffs[i] = pendingNoteOffs[lastIdx]
                }
                pendingNoteOffs.removeLast()
            } else {
                i += 1
            }
        }

        // 4. Schedule Note Ons in [scheduledHorizon, windowEnd]
        let isSolo = !synth.isGMModeEnabled
        while nextNoteIndex < track.notes.count {
            let note = track.notes[nextNoteIndex]
            if note.startTime > windowEnd { break }
            let offsetSamples = sampleOffset(eventMusicalTime: note.startTime, nowMusical: nowMusical, sampleRate: sampleRate)
            synth.scheduleMIDIEvent(
                atSampleTime: AUEventSampleTimeImmediate + offsetSamples,
                status: 0x90 | (note.channel & 0x0F),
                data1: note.pitch,
                data2: note.velocity
            )
            if !isSolo || note.channel != 9 {
                onNoteOn?(note.pitch, note.velocity)
            }
            pendingNoteOffs.append(ScheduledNoteOff(endTime: note.endTime, pitch: note.pitch, channel: note.channel))
            nextNoteIndex += 1
        }

        scheduledHorizon = windowEnd

        // 5. Detect natural end of track (allow brief tail for final note release)
        if nowMusical >= track.duration + 0.35 && nextNoteIndex >= track.notes.count && pendingNoteOffs.isEmpty {
            isPlayingFlag = false
            stopTimer()
            anchorMusicalTime = track.duration
            let finishedCallback = onTrackFinished
            DispatchQueue.main.async {
                finishedCallback?()
            }
        }
    }

    @inline(__always)
    private func sampleOffset(eventMusicalTime: Double, nowMusical: Double, sampleRate: Double) -> AUEventSampleTime {
        let deltaMusical = max(0.0, eventMusicalTime - nowMusical)
        let deltaWall = deltaMusical / tempoScale
        return AUEventSampleTime(deltaWall * sampleRate)
    }

    // MARK: - Binary Search Helpers

    private func lowerBoundNotes(in array: [MIDINoteEvent], time: Double) -> Int {
        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) >> 1
            if array[mid].startTime < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func lowerBoundControls(in array: [MIDIControlEvent], time: Double) -> Int {
        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) >> 1
            if array[mid].time < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func lowerBoundPrograms(in array: [MIDIProgramChangeEvent], time: Double) -> Int {
        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) >> 1
            if array[mid].time < time { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
