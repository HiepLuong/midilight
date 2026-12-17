import Foundation

/// Compact value-type representation of a single MIDI note event.
public struct MIDINoteEvent: Sendable, Equatable {
    public let startTime: Double
    public let duration: Double
    public let pitch: UInt8
    public let velocity: UInt8
    public let channel: UInt8

    public var endTime: Double { startTime + duration }

    public var isBlackKey: Bool {
        switch pitch % 12 {
        case 1, 3, 6, 8, 10: return true
        default: return false
        }
    }

    public init(startTime: Double, duration: Double, pitch: UInt8, velocity: UInt8, channel: UInt8) {
        self.startTime = startTime
        self.duration = duration
        self.pitch = pitch
        self.velocity = velocity
        self.channel = channel
    }
}

/// Compact value-type representation of a MIDI Control Change event (primarily CC64 sustain).
public struct MIDIControlEvent: Sendable, Equatable {
    public let time: Double
    public let channel: UInt8
    public let controller: UInt8
    public let value: UInt8

    public init(time: Double, channel: UInt8, controller: UInt8, value: UInt8) {
        self.time = time
        self.channel = channel
        self.controller = controller
        self.value = value
    }
}

/// Compact value-type representation of a MIDI Program Change event (used in GM mode).
public struct MIDIProgramChangeEvent: Sendable, Equatable {
    public let time: Double
    public let channel: UInt8
    public let program: UInt8

    public init(time: Double, channel: UInt8, program: UInt8) {
        self.time = time
        self.channel = channel
        self.program = program
    }
}

/// Tempo change marker in seconds.
public struct MIDITempoPoint: Sendable, Equatable {
    public let time: Double
    public let bpm: Double

    public init(time: Double, bpm: Double) {
        self.time = time
        self.bpm = bpm
    }
}

/// Lightweight metadata extracted without retaining full note arrays in RAM.
public struct MIDITrackMetadata: Sendable, Equatable, Codable {
    public let title: String
    public let duration: Double
    public let initialBPM: Double

    public init(title: String, duration: Double, initialBPM: Double) {
        self.title = title
        self.duration = duration
        self.initialBPM = initialBPM
    }
}

/// Immutable, compact MIDI timeline parsed lazily when a track is selected.
public struct MIDITrackData: Sendable {
    public let title: String
    public let duration: Double
    public let initialBPM: Double
    /// Sorted ascending by `startTime`.
    public let notes: [MIDINoteEvent]
    /// Sorted ascending by `time` (CC64 sustain events).
    public let sustainEvents: [MIDIControlEvent]
    /// Sorted ascending by `time`.
    public let programChanges: [MIDIProgramChangeEvent]
    /// Sorted ascending by `time`.
    public let tempoMap: [MIDITempoPoint]
    public let trackCount: Int

    public var metadata: MIDITrackMetadata {
        MIDITrackMetadata(title: title, duration: duration, initialBPM: initialBPM)
    }

    public init(
        title: String,
        duration: Double,
        initialBPM: Double,
        notes: [MIDINoteEvent],
        sustainEvents: [MIDIControlEvent],
        programChanges: [MIDIProgramChangeEvent],
        tempoMap: [MIDITempoPoint],
        trackCount: Int
    ) {
        self.title = title
        self.duration = duration
        self.initialBPM = initialBPM
        self.notes = notes
        self.sustainEvents = sustainEvents
        self.programChanges = programChanges
        self.tempoMap = tempoMap
        self.trackCount = trackCount
    }

    /// Reconstructs the active sustain pedal value (0...127) at a given musical timestamp.
    public func sustainValue(at time: Double) -> UInt8 {
        var low = 0
        var high = sustainEvents.count
        while low < high {
            let mid = (low + high) >> 1
            if sustainEvents[mid].time <= time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low > 0 else { return 0 }
        return sustainEvents[low - 1].value
    }

    /// Returns the BPM active at a given musical timestamp.
    public func bpm(at time: Double) -> Double {
        var low = 0
        var high = tempoMap.count
        while low < high {
            let mid = (low + high) >> 1
            if tempoMap[mid].time <= time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low > 0 else { return initialBPM }
        return tempoMap[low - 1].bpm
    }
}
