import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    public var symbolName: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

public struct PlaylistTrack: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var duration: Double
    public var initialBPM: Double
    /// Security-scoped bookmark data for sandboxed persistence across launches.
    public var bookmarkData: Data?
    /// Fallback path for display/debugging when bookmark resolution fails.
    public var lastKnownPath: String

    public init(
        id: UUID = UUID(),
        title: String,
        duration: Double,
        initialBPM: Double,
        bookmarkData: Data?,
        lastKnownPath: String
    ) {
        self.id = id
        self.title = title
        self.duration = duration
        self.initialBPM = initialBPM
        self.bookmarkData = bookmarkData
        self.lastKnownPath = lastKnownPath
    }

    public var formattedDuration: String {
        let total = max(0, Int(duration.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    public var formattedBPM: String {
        "\(Int(initialBPM.rounded())) BPM"
    }
}

public struct Playlist: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var tracks: [PlaylistTrack]

    public init(id: UUID = UUID(), name: String, tracks: [PlaylistTrack] = []) {
        self.id = id
        self.name = name
        self.tracks = tracks
    }
}
