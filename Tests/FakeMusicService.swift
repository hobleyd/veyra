import Foundation
@testable import Veyra

/// A MusicService with canned answers that records what it was asked.
final class FakeMusicService: MusicService, @unchecked Sendable {
    struct Failure: LocalizedError { var errorDescription: String? }

    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.withLock { _calls } }
    private func record(_ call: String) { lock.withLock { _calls.append(call) } }

    var pingResult: Result<Ping, Error> = .success(Ping(version: "1.15.0"))
    var engineSettings = EngineSettings(url: nil, username: nil, maxBitrate: 0, levelling: true, configured: true)
    var albumPages: [[Album]] = []
    var syncItemsResult: [SyncItem] = []
    var searchResult = SearchResults(artists: [], albums: [], songs: [])
    var genresResult: [Genre] = []
    var savedSmartLists: [(id: Int?, name: String, rule: SmartRule)] = []
    var cycle = CycleOrder(order: [], newCycle: false)
    /// Answers cycle_order from the songs asked about, minus those marked
    /// played: a tiny engine, so the player's cycle logic can be tested.
    var simulateCycles = false
    /// Slows these calls down, so tests can make them race.
    var orderDelay: Duration = .zero
    var markDelay: Duration = .zero
    private var played: Set<String> = []

    func settings() async throws -> EngineSettings { record("settings"); return engineSettings }
    func ping() async throws -> Ping { record("ping"); return try pingResult.get() }
    func setMaxBitrate(_ kbps: Int) async throws { record("setMaxBitrate \(kbps)") }
    func setLevelling(_ on: Bool) async throws { record("setLevelling \(on)") }

    func artists() async throws -> [Artist] { [] }
    func artist(id: String) async throws -> ArtistDetail { throw Failure() }
    func album(id: String) async throws -> AlbumDetail { throw Failure() }
    func albumList(_ type: AlbumListType, genre: String?, offset: Int, size: Int) async throws -> [Album] {
        record("albumList \(type.rawValue) \(genre ?? "-") \(offset)")
        let page = offset / size
        return albumPages.indices.contains(page) ? albumPages[page] : []
    }
    func playlists() async throws -> [Playlist] { [] }
    func playlist(id: String) async throws -> PlaylistDetail { throw Failure() }
    func genres() async throws -> [Genre] { genresResult }
    func search(_ query: String) async throws -> SearchResults { record("search \(query)"); return searchResult }

    func smartLists() async throws -> [SmartList] { [] }
    func smartPreview(_ rule: SmartRule) async throws -> SmartPreview {
        record("smartPreview")
        return SmartPreview(count: 2, bytes: 1000, songs: [])
    }
    func saveSmartList(id: Int?, name: String, rule: SmartRule) async throws -> Int {
        lock.withLock { savedSmartLists.append((id, name, rule)) }
        return id ?? 42
    }
    func deleteSmartList(id: Int) async throws { record("deleteSmartList \(id)") }

    func syncItems(kind: String?) async throws -> [SyncItem] { syncItemsResult.filter { kind == nil || $0.kind == kind } }
    func addSyncItem(kind: String, ref: String, name: String, subtitle: String?, coverArt: String?) async throws -> Int { 1 }
    func removeSyncItem(id: Int) async throws {}
    func startSync() async throws {}
    func cancelSync() async throws {}
    func syncStatus() async throws -> SyncStatus { SyncStatus() }

    func libraryItems(kind: String) async throws -> [SyncItem] { [] }
    func libraryItemSongs(id: Int) async throws -> [Song] { [] }
    func libraryAlbums(artistId: String?) async throws -> [Album] { [] }
    func libraryAlbumSongs(id: String) async throws -> [Song] { [] }
    func libraryArtists() async throws -> [Artist] { [] }
    func libraryArtistSongs(id: String) async throws -> [Song] { [] }
    func librarySongs() async throws -> [Song] { [] }
    func storage() async throws -> Storage { Storage(songs: 3, bytes: 300, pending: 0) }
    func removeAllDownloads() async throws { record("removeAllDownloads") }
    var damaged: [DamagedSong] = []
    func damagedSongs() async throws -> [DamagedSong] { damaged }

    func scrobble(songId: String, timeMs: Int) async throws -> Bool { true }
    func cycleOrder(collection: String, songIds: [String], start: String?) async throws -> CycleOrder {
        if orderDelay > .zero { try? await Task.sleep(for: orderDelay) }
        record("cycleOrder \(start ?? "-")")
        guard simulateCycles else { return cycle }
        return lock.withLock {
            var rest = songIds.filter { !played.contains($0) }
            let newCycle = rest.isEmpty
            if newCycle { played = []; rest = songIds }
            // As the engine does: a picked song plays first, played or not.
            if let start, songIds.contains(start) { rest.removeAll { $0 == start }; rest.insert(start, at: 0) }
            return CycleOrder(order: rest, newCycle: newCycle)
        }
    }
    func cyclePlayed(collection: String, songId: String) async throws {
        if markDelay > .zero { try? await Task.sleep(for: markDelay) }
        record("cyclePlayed \(songId)")
        _ = lock.withLock { played.insert(songId) }
    }
    func songAnalysis(id: String) async throws -> SongAnalysis? { nil }

    func castSource(for song: Song) async throws -> CastSource {
        CastSource(url: "http://server/\(song.id)", contentType: "audio/mpeg", coverUrl: nil)
    }
    func songBands(id: String) async throws -> SongBands? { nil }

    var lyricsResult: Result<SongLyrics, Error> = .success(SongLyrics(source: .none, lines: []))
    func lyrics(for song: Song) async throws -> SongLyrics { record("lyrics \(song.id)"); return try lyricsResult.get() }
    func saveGeneratedLyrics(songId: String, lines: [LyricLine]) async throws {
        record("saveGeneratedLyrics \(songId) \(lines.map(\.text))")
    }
}

extension Album {
    init(id: String) { self.init(id: id, name: "Album \(id)") }
}

extension SyncItem {
    static func make(id: Int, kind: String = "album", ref: String, songs: Int = 10, downloaded: Int = 10,
                     bytes: Int = 0, error: String? = nil) -> SyncItem {
        SyncItem(id: id, kind: kind, ref: ref, name: "Item \(id)", subtitle: nil, coverArt: nil, addedAt: 0,
                 syncedAt: nil, error: error, songCount: songs, downloaded: downloaded, bytes: bytes,
                 coverUrl: nil, coverPath: nil)
    }
}
