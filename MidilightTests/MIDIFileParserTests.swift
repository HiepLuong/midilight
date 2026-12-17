import AudioToolbox
import XCTest
@testable import Midilight

final class MIDIFileParserTests: XCTestCase {

    private func createSampleMIDIFile() throws -> URL {
        var seqOpt: MusicSequence?
        XCTAssertEqual(NewMusicSequence(&seqOpt), noErr)
        let seq = try XCTUnwrap(seqOpt)
        defer { DisposeMusicSequence(seq) }

        var tempoTrackOpt: MusicTrack?
        XCTAssertEqual(MusicSequenceGetTempoTrack(seq, &tempoTrackOpt), noErr)
        let tempoTrack = try XCTUnwrap(tempoTrackOpt)
        XCTAssertEqual(MusicTrackNewExtendedTempoEvent(tempoTrack, 0.0, 120.0), noErr)

        var trackOpt: MusicTrack?
        XCTAssertEqual(MusicSequenceNewTrack(seq, &trackOpt), noErr)
        let track = try XCTUnwrap(trackOpt)

        // CC64 Sustain On at beat 0.5, Sustain Off at beat 3.0
        var sustainOn = MIDIChannelMessage(status: 0xB0, data1: 64, data2: 127, reserved: 0)
        XCTAssertEqual(MusicTrackNewMIDIChannelEvent(track, 0.5, &sustainOn), noErr)
        var sustainOff = MIDIChannelMessage(status: 0xB0, data1: 64, data2: 0, reserved: 0)
        XCTAssertEqual(MusicTrackNewMIDIChannelEvent(track, 3.0, &sustainOff), noErr)

        // Notes: C4, E4, G4, C5
        let pitches: [UInt8] = [60, 64, 67, 72]
        for (idx, pitch) in pitches.enumerated() {
            var note = MIDINoteMessage(channel: 0, note: pitch, velocity: 96, releaseVelocity: 0, duration: 0.75)
            XCTAssertEqual(MusicTrackNewMIDINoteEvent(track, MusicTimeStamp(idx), &note), noErr)
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("midilight_test_\(UUID().uuidString).mid")
        XCTAssertEqual(MusicSequenceFileCreate(seq, url as CFURL, .midiType, .eraseFile, 480), noErr)
        return url
    }

    func testParseFullMIDIAndSustainReconstruction() throws {
        let url = try createSampleMIDIFile()
        defer { try? FileManager.default.removeItem(at: url) }

        let parsed = try MIDIFileParser.parse(url: url)
        XCTAssertEqual(parsed.notes.count, 4)
        XCTAssertEqual(parsed.initialBPM, 120.0, accuracy: 0.5)
        XCTAssertEqual(parsed.notes.map(\.pitch), [60, 64, 67, 72])
        XCTAssertGreaterThan(parsed.duration, 1.5)

        // At 120 BPM, beat 0.5 = 0.25s, beat 3.0 = 1.5s
        XCTAssertEqual(parsed.sustainValue(at: 0.1), 0)
        XCTAssertEqual(parsed.sustainValue(at: 0.5), 127)
        XCTAssertEqual(parsed.sustainValue(at: 1.6), 0)

        let meta = try MIDIFileParser.parseMetadata(url: url)
        XCTAssertEqual(meta.initialBPM, 120.0, accuracy: 0.5)
        XCTAssertGreaterThan(meta.duration, 1.5)
    }

    func testCorruptFileThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("corrupt_\(UUID().uuidString).mid")
        try Data("not a midi file".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try MIDIFileParser.parse(url: url))
    }

    func testAudioRingBufferWrapAround() {
        let ring = AudioRingBuffer(capacity: 1024)
        var srcL = [Float](repeating: 0, count: 600)
        var srcR = [Float](repeating: 0, count: 600)
        for i in 0..<600 {
            srcL[i] = Float(i)
            srcR[i] = Float(i) * -1.0
        }
        // Write 3 times (1800 > 1024) to force wrap-around
        for _ in 0..<3 {
            srcL.withUnsafeBufferPointer { lPtr in
                srcR.withUnsafeBufferPointer { rPtr in
                    ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: 600)
                }
            }
        }
        var dstL = [Float](repeating: 0, count: 600)
        var dstR = [Float](repeating: 0, count: 600)
        dstL.withUnsafeMutableBufferPointer { lPtr in
            dstR.withUnsafeMutableBufferPointer { rPtr in
                ring.readLatest(count: 600, intoLeft: lPtr.baseAddress!, intoRight: rPtr.baseAddress!)
            }
        }
        XCTAssertEqual(dstL[0], 0.0, accuracy: 0.0001)
        XCTAssertEqual(dstL[599], 599.0, accuracy: 0.0001)
        XCTAssertEqual(dstR[599], -599.0, accuracy: 0.0001)
    }
}
