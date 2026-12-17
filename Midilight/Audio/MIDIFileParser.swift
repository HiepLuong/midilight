import AudioToolbox
import Foundation

public enum MIDIParseError: LocalizedError {
    case failedToCreateSequence(OSStatus)
    case failedToLoadFile(URL, OSStatus)
    case emptyOrCorruptMIDI(URL)

    public var errorDescription: String? {
        switch self {
        case .failedToCreateSequence(let status):
            return "Could not initialize MIDI parser (OSStatus \(status))."
        case .failedToLoadFile(let url, let status):
            return "Could not load MIDI file '\(url.lastPathComponent)' (OSStatus \(status))."
        case .emptyOrCorruptMIDI(let url):
            return "'\(url.lastPathComponent)' contains no playable MIDI events or is corrupted."
        }
    }
}

/// Parses Standard MIDI Files (Format 0 and Format 1) using AudioToolbox into compact value types.
public enum MIDIFileParser {

    /// Full parse of a `.mid` / `.midi` file into an immutable `MIDITrackData`.
    public static func parse(url: URL) throws -> MIDITrackData {
        var sequenceOpt: MusicSequence?
        let createStatus = NewMusicSequence(&sequenceOpt)
        guard createStatus == noErr, let sequence = sequenceOpt else {
            throw MIDIParseError.failedToCreateSequence(createStatus)
        }
        defer { DisposeMusicSequence(sequence) }

        let loadStatus = MusicSequenceFileLoad(sequence, url as CFURL, .midiType, MusicSequenceLoadFlags())
        guard loadStatus == noErr else {
            throw MIDIParseError.failedToLoadFile(url, loadStatus)
        }

        // 1. Parse tempo track
        var tempoMap: [MIDITempoPoint] = []
        var tempoTrackOpt: MusicTrack?
        if MusicSequenceGetTempoTrack(sequence, &tempoTrackOpt) == noErr, let tempoTrack = tempoTrackOpt {
            var iterOpt: MusicEventIterator?
            if NewMusicEventIterator(tempoTrack, &iterOpt) == noErr, let iter = iterOpt {
                defer { DisposeMusicEventIterator(iter) }
                var hasCurrent: DarwinBoolean = false
                MusicEventIteratorHasCurrentEvent(iter, &hasCurrent)
                while hasCurrent.boolValue {
                    var timeStamp: MusicTimeStamp = 0
                    var eventType: MusicEventType = 0
                    var eventData: UnsafeRawPointer?
                    var eventDataSize: UInt32 = 0
                    if MusicEventIteratorGetEventInfo(iter, &timeStamp, &eventType, &eventData, &eventDataSize) == noErr,
                       eventType == kMusicEventType_ExtendedTempo,
                       let ptr = eventData {
                        let tempo = ptr.load(as: ExtendedTempoEvent.self)
                        var seconds: Float64 = 0
                        if MusicSequenceGetSecondsForBeats(sequence, timeStamp, &seconds) == noErr, tempo.bpm > 0 {
                            tempoMap.append(MIDITempoPoint(time: max(0, seconds), bpm: tempo.bpm))
                        }
                    }
                    MusicEventIteratorNextEvent(iter)
                    MusicEventIteratorHasCurrentEvent(iter, &hasCurrent)
                }
            }
        }
        tempoMap.sort { $0.time < $1.time }
        let initialBPM = tempoMap.first?.bpm ?? 120.0

        // 2. Parse all musical tracks
        var trackCount: UInt32 = 0
        MusicSequenceGetTrackCount(sequence, &trackCount)

        var notes: [MIDINoteEvent] = []
        var sustainEvents: [MIDIControlEvent] = []
        var programChanges: [MIDIProgramChangeEvent] = []
        var maxEndTime: Double = 0.0

        for i in 0..<trackCount {
            var trackOpt: MusicTrack?
            guard MusicSequenceGetIndTrack(sequence, i, &trackOpt) == noErr, let track = trackOpt else {
                continue
            }
            var iterOpt: MusicEventIterator?
            guard NewMusicEventIterator(track, &iterOpt) == noErr, let iter = iterOpt else {
                continue
            }
            defer { DisposeMusicEventIterator(iter) }

            var hasCurrent: DarwinBoolean = false
            MusicEventIteratorHasCurrentEvent(iter, &hasCurrent)
            while hasCurrent.boolValue {
                var beatStamp: MusicTimeStamp = 0
                var eventType: MusicEventType = 0
                var eventData: UnsafeRawPointer?
                var eventDataSize: UInt32 = 0

                if MusicEventIteratorGetEventInfo(iter, &beatStamp, &eventType, &eventData, &eventDataSize) == noErr,
                   let ptr = eventData {
                    var startSeconds: Float64 = 0
                    MusicSequenceGetSecondsForBeats(sequence, beatStamp, &startSeconds)
                    let safeStart = max(0.0, startSeconds)

                    switch eventType {
                    case kMusicEventType_MIDINoteMessage:
                        let msg = ptr.load(as: MIDINoteMessage.self)
                        if msg.velocity > 0 {
                            let endBeat = beatStamp + MusicTimeStamp(max(0.01, msg.duration))
                            var endSeconds: Float64 = safeStart + 0.05
                            MusicSequenceGetSecondsForBeats(sequence, endBeat, &endSeconds)
                            let dur = max(0.02, endSeconds - safeStart)
                            notes.append(MIDINoteEvent(
                                startTime: safeStart,
                                duration: dur,
                                pitch: msg.note,
                                velocity: msg.velocity,
                                channel: msg.channel
                            ))
                            let endTime = safeStart + dur
                            if endTime > maxEndTime { maxEndTime = endTime }
                        }

                    case kMusicEventType_MIDIChannelMessage:
                        let msg = ptr.load(as: MIDIChannelMessage.self)
                        let statusHigh = msg.status & 0xF0
                        let channel = msg.status & 0x0F
                        if statusHigh == 0xB0 && msg.data1 == 64 {
                            // CC64 Sustain Pedal
                            sustainEvents.append(MIDIControlEvent(
                                time: safeStart,
                                channel: channel,
                                controller: 64,
                                value: msg.data2
                            ))
                            if safeStart > maxEndTime { maxEndTime = safeStart }
                        } else if statusHigh == 0xC0 {
                            // Program Change (retained for GM mode)
                            programChanges.append(MIDIProgramChangeEvent(
                                time: safeStart,
                                channel: channel,
                                program: msg.data1
                            ))
                        }

                    default:
                        break
                    }
                }

                MusicEventIteratorNextEvent(iter)
                MusicEventIteratorHasCurrentEvent(iter, &hasCurrent)
            }
        }

        guard !notes.isEmpty else {
            throw MIDIParseError.emptyOrCorruptMIDI(url)
        }

        notes.sort {
            if $0.startTime == $1.startTime { return $0.pitch < $1.pitch }
            return $0.startTime < $1.startTime
        }
        sustainEvents.sort { $0.time < $1.time }
        programChanges.sort { $0.time < $1.time }

        let title = url.deletingPathExtension().lastPathComponent
        return MIDITrackData(
            title: title,
            duration: max(maxEndTime, 0.1),
            initialBPM: initialBPM,
            notes: notes,
            sustainEvents: sustainEvents,
            programChanges: programChanges,
            tempoMap: tempoMap,
            trackCount: Int(trackCount)
        )
    }

    /// Lightweight metadata scan for playlist population without retaining note arrays in memory.
    public static func parseMetadata(url: URL) throws -> MIDITrackMetadata {
        var sequenceOpt: MusicSequence?
        let createStatus = NewMusicSequence(&sequenceOpt)
        guard createStatus == noErr, let sequence = sequenceOpt else {
            throw MIDIParseError.failedToCreateSequence(createStatus)
        }
        defer { DisposeMusicSequence(sequence) }

        let loadStatus = MusicSequenceFileLoad(sequence, url as CFURL, .midiType, MusicSequenceLoadFlags())
        guard loadStatus == noErr else {
            throw MIDIParseError.failedToLoadFile(url, loadStatus)
        }

        var initialBPM = 120.0
        var tempoTrackOpt: MusicTrack?
        if MusicSequenceGetTempoTrack(sequence, &tempoTrackOpt) == noErr, let tempoTrack = tempoTrackOpt {
            var iterOpt: MusicEventIterator?
            if NewMusicEventIterator(tempoTrack, &iterOpt) == noErr, let iter = iterOpt {
                defer { DisposeMusicEventIterator(iter) }
                var hasCurrent: DarwinBoolean = false
                MusicEventIteratorHasCurrentEvent(iter, &hasCurrent)
                while hasCurrent.boolValue {
                    var ts: MusicTimeStamp = 0
                    var eventType: MusicEventType = 0
                    var data: UnsafeRawPointer?
                    var size: UInt32 = 0
                    if MusicEventIteratorGetEventInfo(iter, &ts, &eventType, &data, &size) == noErr,
                       eventType == kMusicEventType_ExtendedTempo,
                       let ptr = data {
                        let bpm = ptr.load(as: ExtendedTempoEvent.self).bpm
                        if bpm > 0 {
                            initialBPM = bpm
                            break
                        }
                    }
                    MusicEventIteratorNextEvent(iter)
                    MusicEventIteratorHasCurrentEvent(iter, &hasCurrent)
                }
            }
        }

        var trackCount: UInt32 = 0
        MusicSequenceGetTrackCount(sequence, &trackCount)
        var maxBeats: MusicTimeStamp = 0
        for i in 0..<trackCount {
            var trackOpt: MusicTrack?
            if MusicSequenceGetIndTrack(sequence, i, &trackOpt) == noErr, let track = trackOpt {
                var length: MusicTimeStamp = 0
                var size = UInt32(MemoryLayout<MusicTimeStamp>.size)
                if MusicTrackGetProperty(track, kSequenceTrackProperty_TrackLength, &length, &size) == noErr {
                    if length > maxBeats { maxBeats = length }
                }
            }
        }

        var durationSeconds: Float64 = 0
        if maxBeats > 0 {
            MusicSequenceGetSecondsForBeats(sequence, maxBeats, &durationSeconds)
        }
        let title = url.deletingPathExtension().lastPathComponent
        return MIDITrackMetadata(
            title: title,
            duration: max(0.1, durationSeconds),
            initialBPM: initialBPM
        )
    }
}
