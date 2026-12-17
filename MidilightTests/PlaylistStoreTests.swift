import AudioToolbox
import XCTest
@testable import Midilight

@MainActor
final class PlaylistStoreTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("midilight_playlist_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeMIDI(named name: String) throws -> URL {
        var seqOpt: MusicSequence?
        NewMusicSequence(&seqOpt)
        let seq = try XCTUnwrap(seqOpt)
        defer { DisposeMusicSequence(seq) }

        var trackOpt: MusicTrack?
        MusicSequenceNewTrack(seq, &trackOpt)
        let track = try XCTUnwrap(trackOpt)
        var note = MIDINoteMessage(channel: 0, note: 60, velocity: 90, releaseVelocity: 0, duration: 1.0)
        MusicTrackNewMIDINoteEvent(track, 0.0, &note)

        let url = tempDir.appendingPathComponent("\(name).mid")
        XCTAssertEqual(MusicSequenceFileCreate(seq, url as CFURL, .midiType, .eraseFile, 480), noErr)
        return url
    }

    func testPlaylistPersistenceSearchAndRepeatModes() throws {
        let storage = tempDir.appendingPathComponent("playlists.json")
        let store = PlaylistStore(storageURL: storage)

        let m1 = try makeMIDI(named: "Chopin Nocturne")
        let m2 = try makeMIDI(named: "Debussy Clair de Lune")
        let added = store.addMIDIURLs([m1, m2])
        XCTAssertEqual(added.count, 2)

        // Search filter
        store.searchQuery = "debussy"
        XCTAssertEqual(store.filteredTracks.count, 1)
        XCTAssertEqual(store.filteredTracks.first?.title, "Debussy Clair de Lune")
        store.searchQuery = ""

        // Repeat modes
        store.repeatMode = .off
        XCTAssertEqual(store.nextTrack(after: added[0].id)?.id, added[1].id)
        XCTAssertNil(store.nextTrack(after: added[1].id, manualSkip: false))

        store.repeatMode = .all
        XCTAssertEqual(store.nextTrack(after: added[1].id, manualSkip: false)?.id, added[0].id)

        store.repeatMode = .one
        XCTAssertEqual(store.nextTrack(after: added[0].id, manualSkip: false)?.id, added[0].id)

        // Rename & Delete playlist
        store.renameSelectedPlaylist(to: "Late Night Chopin")
        XCTAssertEqual(store.selectedPlaylist.name, "Late Night Chopin")
        store.deleteSelectedPlaylist()
        XCTAssertEqual(store.playlists.count, 1)
        XCTAssertEqual(store.selectedPlaylist.name, "Piano Library")
        XCTAssertTrue(store.selectedPlaylist.tracks.isEmpty)

        // Persistence reload
        let reloaded = PlaylistStore(storageURL: storage)
        XCTAssertEqual(reloaded.selectedPlaylist.name, "Piano Library")
    }
}
