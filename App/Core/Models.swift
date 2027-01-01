import Foundation

// The engine's JSON, as Swift types. Field names match core/src (camelCase).

struct Song: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var album: String?
    var albumId: String?
    var artist: String?
    var artistId: String?
    var track: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var duration: Int?
    var bitRate: Int?
    var suffix: String?
    var size: Int?
    var coverArt: String?
    /// The downloaded file, if it has been synced.
    var localPath: String?
    var streamUrl: String?
    var coverUrl: String?
    var coverPath: String?

    var isDownloaded: Bool { Engine.shared.resolveLocal(localPath) != nil }

    /// Where to play it from: the file if there is one, else the server.
    var playbackURL: URL? {
        if let local = Engine.shared.resolveLocal(localPath) { return local }
        return streamUrl.flatMap(URL.init(string:))
    }

    var subtitle: String {
        [artist, album].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Where a Chromecast gets a song from: the server, in a format it plays.
struct CastSource: Codable, Equatable {
    var url: String
    var contentType: String
    var coverUrl: String?
}

/// A downloaded song's bass, middle and treble, `hz` times a second.
struct SongBands: Codable, Equatable {
    var hz: Int
    var bands: [UInt8]
}

struct Album: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var artist: String?
    var artistId: String?
    var coverArt: String?
    var songCount: Int?
    var duration: Int?
    var year: Int?
    var genre: String?
    var coverUrl: String?
    var coverPath: String?
    /// The sync item id, when this album is set to sync.
    var synced: Int?
}

struct Artist: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var coverArt: String?
    var albumCount: Int?
    var songCount: Int?
    var coverUrl: String?
    var coverPath: String?
    var synced: Int?
}

struct Playlist: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var owner: String?
    var songCount: Int?
    var duration: Int?
    var coverArt: String?
    var coverUrl: String?
    var coverPath: String?
    var synced: Int?
}

struct Genre: Codable, Identifiable, Hashable {
    var value: String
    var songCount: Int?
    var albumCount: Int?
    var id: String { value }
}

enum AlbumListType: String, Codable, CaseIterable, Identifiable {
    case newest, recent, frequent, random, starred, highest, alphabeticalByName, alphabeticalByArtist
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newest: "Recently Added"
        case .recent: "Recently Played"
        case .frequent: "Most Played"
        case .random: "Random"
        case .starred: "Starred"
        case .highest: "Top Rated"
        case .alphabeticalByName: "By Name"
        case .alphabeticalByArtist: "By Artist"
        }
    }
}

struct SmartRule: Codable, Hashable {
    var genres: [String]? = nil
    var fromYear: Int? = nil
    var toYear: Int? = nil
    var list: AlbumListType? = nil
    var limit: Int = 500
}

struct SmartList: Codable, Identifiable, Hashable {
    let id: Int
    var name: String
    var rule: SmartRule
    var preset: Bool
    var description: String
    var synced: Int?
}

struct SmartPreview: Codable {
    var count: Int
    var bytes: Int
    var songs: [Song]
}

/// Something set to sync.
struct SyncItem: Codable, Identifiable, Hashable {
    let id: Int
    var kind: String
    var ref: String
    var name: String
    var subtitle: String?
    var coverArt: String?
    var addedAt: Int
    var syncedAt: Int?
    var error: String?
    var songCount: Int
    var downloaded: Int
    var bytes: Int
    var coverUrl: String?
    var coverPath: String?

    var kindTitle: String {
        switch kind {
        case "album": "Album"
        case "artist": "Artist"
        case "playlist": "Playlist"
        case "smart": "Smart list"
        default: kind.capitalized
        }
    }
}

struct SyncStatus: Codable, Equatable {
    var running = false
    var phase = "idle"
    var current: String?
    var done = 0
    var total = 0
    var bytesDone = 0
    var bytesTotal = 0
    var failed = 0
    var errors: [String] = []
    var finishedAt: Int?
    var result: String?

    var fraction: Double {
        if phase == "downloading", bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return total > 0 ? Double(done) / Double(total) : 0
    }

    var phaseTitle: String {
        switch phase {
        case "checking": "Checking the server"
        case "downloading": "Downloading \(min(done + 1, total)) of \(total)"
        case "rechecking": "Checking damaged songs \(min(done + 1, total)) of \(total)"
        case "covers": "Fetching cover art"
        case "analyzing": "Measuring loudness \(min(done + 1, total)) of \(total)"
        case "cleaning": "Tidying up"
        default: "Idle"
        }
    }
}

struct Storage: Codable {
    var songs: Int
    var bytes: Int
    var pending: Int
}

struct EngineSettings: Codable {
    var url: String?
    var username: String?
    var maxBitrate: Int
    var levelling: Bool
    var configured: Bool
}

/// The rest of a collection's shuffle cycle (song ids, in playing order).
struct CycleOrder: Codable, Equatable {
    var order: [String]
    var newCycle: Bool
}

/// A downloaded song whose file is damaged, and how much of it plays.
struct DamagedSong: Codable, Identifiable {
    var song: Song
    /// 0...1
    var decoded: Double
    var id: String { song.id }
}

/// A downloaded song's measured loudness and waveform.
struct SongAnalysis: Codable, Equatable {
    var gainDb: Double
    var loudness: Double
    var peak: Double
    /// Peaks of equal slices of the song, 0-255.
    var waveform: [UInt8]
}

struct ArtistDetail: Codable {
    var artist: Artist
    var albums: [Album]
}

struct AlbumDetail: Codable {
    var album: Album
    var songs: [Song]
}

struct PlaylistDetail: Codable {
    var playlist: Playlist
    var songs: [Song]
}

struct SearchResults: Codable {
    var artists: [Artist]
    var albums: [Album]
    var songs: [Song]
}

struct Ping: Codable {
    var version: String
}

// MARK: - Formatting

enum Format {
    static func duration(_ seconds: Int?) -> String {
        guard let s = seconds, s > 0 else { return "" }
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        return duration(Int(seconds)).isEmpty ? "0:00" : duration(Int(seconds))
    }

    static func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}
