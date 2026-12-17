import Foundation
import Observation

/// Manages user playlists persisted as JSON with macOS security-scoped bookmarks.
/// Parses only lightweight metadata (title, duration, BPM) on import—never loads full MIDI note arrays into RAM.
@Observable
@MainActor
public final class PlaylistStore {
    public var playlists: [Playlist] = []
    public var selectedPlaylistID: UUID
    public var searchQuery: String = ""
    public var isShuffleEnabled: Bool = false
    public var repeatMode: RepeatMode = .off

    private let storageURL: URL
    private let fm = FileManager.default
    @ObservationIgnored private var activeScopedURLs: [UUID: URL] = [:]

    public init(storageURL: URL? = nil) {
        if let customURL = storageURL {
            self.storageURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let root = appSupport.appendingPathComponent("Midilight", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.storageURL = root.appendingPathComponent("playlists.json")
        }

        let defaultPlaylist = Playlist(name: "Piano Library")
        self.selectedPlaylistID = defaultPlaylist.id
        loadFromDisk()
        if playlists.isEmpty {
            playlists = [defaultPlaylist]
            selectedPlaylistID = defaultPlaylist.id
            saveToDisk()
        } else if !playlists.contains(where: { $0.id == selectedPlaylistID }) {
            selectedPlaylistID = playlists[0].id
        }
    }

    public var selectedPlaylist: Playlist {
        playlists.first(where: { $0.id == selectedPlaylistID }) ?? playlists[0]
    }

    public var filteredTracks: [PlaylistTrack] {
        let tracks = selectedPlaylist.tracks
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return tracks }
        return tracks.filter { $0.title.lowercased().contains(q) }
    }

    // MARK: - Playlist CRUD

    public func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = Playlist(name: trimmed.isEmpty ? "Untitled Playlist" : trimmed)
        playlists.append(playlist)
        selectedPlaylistID = playlist.id
        saveToDisk()
    }

    public func renameSelectedPlaylist(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = playlists.firstIndex(where: { $0.id == selectedPlaylistID }) else { return }
        playlists[idx].name = trimmed
        saveToDisk()
    }

    public func deleteSelectedPlaylist() {
        playlists.removeAll { $0.id == selectedPlaylistID }
        if playlists.isEmpty {
            let fresh = Playlist(name: "Piano Library")
            playlists = [fresh]
            selectedPlaylistID = fresh.id
        } else {
            selectedPlaylistID = playlists[0].id
        }
        saveToDisk()
    }

    // MARK: - Track Import (Files & Folders, Lazy Metadata Only)

    @discardableResult
    public func addMIDIURLs(_ urls: [URL]) -> [PlaylistTrack] {
        let expanded = expandMIDIURLs(urls)
        guard !expanded.isEmpty,
              let idx = playlists.firstIndex(where: { $0.id == selectedPlaylistID }) else {
            return []
        }

        var added: [PlaylistTrack] = []
        for url in expanded {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            guard let meta = try? MIDIFileParser.parseMetadata(url: url) else {
                continue
            }

            let bookmark = try? url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )

            let track = PlaylistTrack(
                title: meta.title,
                duration: meta.duration,
                initialBPM: meta.initialBPM,
                bookmarkData: bookmark,
                lastKnownPath: url.path
            )
            playlists[idx].tracks.append(track)
            added.append(track)
        }

        if !added.isEmpty {
            saveToDisk()
        }
        return added
    }

    public func removeTracks(ids: Set<UUID>) {
        guard let idx = playlists.firstIndex(where: { $0.id == selectedPlaylistID }) else { return }
        playlists[idx].tracks.removeAll { ids.contains($0.id) }
        saveToDisk()
    }

    public func moveTracks(from source: IndexSet, to destination: Int) {
        guard let idx = playlists.firstIndex(where: { $0.id == selectedPlaylistID }) else { return }
        playlists[idx].tracks.move(fromOffsets: source, toOffset: destination)
        saveToDisk()
    }

    public func moveTrack(id draggedID: UUID, toTargetID targetID: UUID) {
        guard draggedID != targetID,
              let pIdx = playlists.firstIndex(where: { $0.id == selectedPlaylistID }),
              let fromIdx = playlists[pIdx].tracks.firstIndex(where: { $0.id == draggedID }),
              let toIdx = playlists[pIdx].tracks.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        let item = playlists[pIdx].tracks.remove(at: fromIdx)
        playlists[pIdx].tracks.insert(item, at: toIdx)
        saveToDisk()
    }

    // MARK: - Security-Scoped Bookmark Resolution

    /// Resolves a track's security-scoped bookmark (refreshing stale bookmarks automatically).
    /// Returns the URL and a boolean indicating whether `stopAccessingSecurityScopedResource()` must be called.
    public func resolveURL(for track: PlaylistTrack) -> (url: URL, isSecurityScoped: Bool)? {
        if let bookmark = track.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let started = resolved.startAccessingSecurityScopedResource()
                if isStale, let refreshed = try? resolved.bookmarkData(
                    options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    updateBookmark(refreshed, forTrackID: track.id)
                }
                if fm.fileExists(atPath: resolved.path) {
                    return (resolved, started)
                }
                if started { resolved.stopAccessingSecurityScopedResource() }
            }
        }
        // Fallback to lastKnownPath (e.g., for unit tests or non-sandboxed paths)
        let fallback = URL(fileURLWithPath: track.lastKnownPath)
        if fm.fileExists(atPath: fallback.path) {
            return (fallback, false)
        }
        return nil
    }

    private func updateBookmark(_ data: Data, forTrackID id: UUID) {
        for pIdx in playlists.indices {
            if let tIdx = playlists[pIdx].tracks.firstIndex(where: { $0.id == id }) {
                playlists[pIdx].tracks[tIdx].bookmarkData = data
                saveToDisk()
                return
            }
        }
    }

    // MARK: - Next / Previous Track Selection (Shuffle + Repeat)

    public func nextTrack(after currentTrackID: UUID?, manualSkip: Bool = false) -> PlaylistTrack? {
        let tracks = selectedPlaylist.tracks
        guard !tracks.isEmpty else { return nil }

        if !manualSkip && repeatMode == .one, let id = currentTrackID,
           let current = tracks.first(where: { $0.id == id }) {
            return current
        }

        if isShuffleEnabled {
            if tracks.count == 1 { return tracks[0] }
            let candidates = tracks.filter { $0.id != currentTrackID }
            return candidates.randomElement() ?? tracks[0]
        }

        guard let id = currentTrackID, let idx = tracks.firstIndex(where: { $0.id == id }) else {
            return tracks[0]
        }
        let nextIdx = idx + 1
        if nextIdx < tracks.count {
            return tracks[nextIdx]
        }
        return (repeatMode == .all || manualSkip) ? tracks[0] : nil
    }

    public func previousTrack(before currentTrackID: UUID?) -> PlaylistTrack? {
        let tracks = selectedPlaylist.tracks
        guard !tracks.isEmpty else { return nil }
        guard let id = currentTrackID, let idx = tracks.firstIndex(where: { $0.id == id }) else {
            return tracks[0]
        }
        let prevIdx = idx - 1
        if prevIdx >= 0 {
            return tracks[prevIdx]
        }
        return tracks[tracks.count - 1]
    }

    // MARK: - Helpers & Disk Persistence

    private func expandMIDIURLs(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    if let enumerator = fm.enumerator(
                        at: url,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for case let fileURL as URL in enumerator {
                            let ext = fileURL.pathExtension.lowercased()
                            if ext == "mid" || ext == "midi" {
                                result.append(fileURL)
                            }
                        }
                    }
                } else {
                    let ext = url.pathExtension.lowercased()
                    if ext == "mid" || ext == "midi" {
                        result.append(url)
                    }
                }
            }
        }
        return result.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([Playlist].self, from: data) else {
            return
        }
        playlists = decoded
    }

    public func saveToDisk() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(playlists) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
