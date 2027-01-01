import Foundation

/// Everything the app asks of the engine, typed. Screens, view models, the
/// player and CarPlay depend on this protocol, not on the engine, so tests can
/// give them a fake.
protocol MusicService: Sendable {
    // Server and account
    func settings() async throws -> EngineSettings
    func ping() async throws -> Ping
    func setMaxBitrate(_ kbps: Int) async throws
    func setLevelling(_ on: Bool) async throws

    // Browsing the server
    func artists() async throws -> [Artist]
    func artist(id: String) async throws -> ArtistDetail
    func album(id: String) async throws -> AlbumDetail
    func albumList(_ type: AlbumListType, genre: String?, offset: Int, size: Int) async throws -> [Album]
    func playlists() async throws -> [Playlist]
    func playlist(id: String) async throws -> PlaylistDetail
    func genres() async throws -> [Genre]
    func search(_ query: String) async throws -> SearchResults

    // Smart lists
    func smartLists() async throws -> [SmartList]
    func smartPreview(_ rule: SmartRule) async throws -> SmartPreview
    func saveSmartList(id: Int?, name: String, rule: SmartRule) async throws -> Int
    func deleteSmartList(id: Int) async throws

    // What syncs
    func syncItems(kind: String?) async throws -> [SyncItem]
    func addSyncItem(kind: String, ref: String, name: String, subtitle: String?, coverArt: String?) async throws -> Int
    func removeSyncItem(id: Int) async throws
    func startSync() async throws
    func cancelSync() async throws
    func syncStatus() async throws -> SyncStatus

    // What's on the phone
    func libraryItems(kind: String) async throws -> [SyncItem]
    func libraryItemSongs(id: Int) async throws -> [Song]
    func libraryAlbums(artistId: String?) async throws -> [Album]
    func libraryAlbumSongs(id: String) async throws -> [Song]
    func libraryArtists() async throws -> [Artist]
    func libraryArtistSongs(id: String) async throws -> [Song]
    func librarySongs() async throws -> [Song]
    func storage() async throws -> Storage
    func removeAllDownloads() async throws
    func damagedSongs() async throws -> [DamagedSong]

    // Playback
    func scrobble(songId: String, timeMs: Int) async throws -> Bool
    func cycleOrder(collection: String, songIds: [String], start: String?) async throws -> CycleOrder
    func cyclePlayed(collection: String, songId: String) async throws
    func songAnalysis(id: String) async throws -> SongAnalysis?

    // Chromecast
    func castSource(for song: Song) async throws -> CastSource
    /// Nil if it isn't downloaded. Decodes the file, so it takes a moment.
    func songBands(id: String) async throws -> SongBands?

    // Lyrics
    /// Saved ones, or looked up (which fails when offline).
    func lyrics(for song: Song) async throws -> SongLyrics
    func saveGeneratedLyrics(songId: String, lines: [LyricLine]) async throws
}

/// The real thing, over the Rust engine.
struct EngineMusicService: MusicService {
    static let shared = EngineMusicService(engine: Engine.shared)

    let engine: EngineCalling

    private func call<T: Decodable>(_ method: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        try await engine.call(method, args, as: type)
    }

    private func run(_ method: String, _ args: [String: Any] = [:]) async throws {
        _ = try await engine.call(method, args, as: Nothing.self)
    }

    func settings() async throws -> EngineSettings { try await call("settings") }
    func ping() async throws -> Ping { try await call("ping") }
    func setMaxBitrate(_ kbps: Int) async throws { try await run("set_max_bitrate", ["maxBitrate": kbps]) }
    func setLevelling(_ on: Bool) async throws { try await run("set_levelling", ["on": on]) }

    func artists() async throws -> [Artist] { try await call("artists") }
    func artist(id: String) async throws -> ArtistDetail { try await call("artist", ["id": id]) }
    func album(id: String) async throws -> AlbumDetail { try await call("album", ["id": id]) }
    func albumList(_ type: AlbumListType, genre: String?, offset: Int, size: Int) async throws -> [Album] {
        var args: [String: Any] = ["type": genre != nil ? "byGenre" : type.rawValue, "size": size, "offset": offset]
        if let genre { args["genre"] = genre }
        return try await call("album_list", args)
    }
    func playlists() async throws -> [Playlist] { try await call("playlists") }
    func playlist(id: String) async throws -> PlaylistDetail { try await call("playlist", ["id": id]) }
    func genres() async throws -> [Genre] { try await call("genres") }
    func search(_ query: String) async throws -> SearchResults { try await call("search", ["query": query]) }

    func smartLists() async throws -> [SmartList] { try await call("smart_lists") }
    func smartPreview(_ rule: SmartRule) async throws -> SmartPreview {
        try await call("smart_preview", ["rule": rule.jsonObject])
    }
    func saveSmartList(id: Int?, name: String, rule: SmartRule) async throws -> Int {
        var args: [String: Any] = ["name": name, "rule": rule.jsonObject]
        if let id { args["id"] = id }
        return try await call("smart_save", args)
    }
    func deleteSmartList(id: Int) async throws { try await run("smart_delete", ["id": id]) }

    func syncItems(kind: String?) async throws -> [SyncItem] {
        try await call("sync_items", kind.map { ["kind": $0] } ?? [:])
    }
    func addSyncItem(kind: String, ref: String, name: String, subtitle: String?, coverArt: String?) async throws -> Int {
        var args: [String: Any] = ["kind": kind, "ref": ref, "name": name]
        if let subtitle { args["subtitle"] = subtitle }
        if let coverArt { args["coverArt"] = coverArt }
        return try await call("sync_add", args)
    }
    func removeSyncItem(id: Int) async throws { try await run("sync_remove", ["id": id]) }
    func startSync() async throws { try await run("sync_start") }
    func cancelSync() async throws { try await run("sync_cancel") }
    func syncStatus() async throws -> SyncStatus { try await call("sync_status") }

    func libraryItems(kind: String) async throws -> [SyncItem] { try await call("lib_items", ["kind": kind]) }
    func libraryItemSongs(id: Int) async throws -> [Song] { try await call("lib_item_songs", ["id": id]) }
    func libraryAlbums(artistId: String?) async throws -> [Album] {
        try await call("lib_albums", artistId.map { ["artistId": $0] } ?? [:])
    }
    func libraryAlbumSongs(id: String) async throws -> [Song] { try await call("lib_album_songs", ["id": id]) }
    func libraryArtists() async throws -> [Artist] { try await call("lib_artists") }
    func libraryArtistSongs(id: String) async throws -> [Song] { try await call("lib_artist_songs", ["id": id]) }
    func librarySongs() async throws -> [Song] { try await call("lib_songs") }
    func storage() async throws -> Storage { try await call("storage") }
    func removeAllDownloads() async throws { try await run("remove_all_downloads") }
    func damagedSongs() async throws -> [DamagedSong] { try await call("damaged_songs") }

    func scrobble(songId: String, timeMs: Int) async throws -> Bool {
        try await call("scrobble", ["id": songId, "time": timeMs])
    }
    func cycleOrder(collection: String, songIds: [String], start: String?) async throws -> CycleOrder {
        var args: [String: Any] = ["collection": collection, "songIds": songIds]
        if let start { args["start"] = start }
        return try await call("cycle_order", args)
    }
    func cyclePlayed(collection: String, songId: String) async throws {
        try await run("cycle_played", ["collection": collection, "id": songId])
    }
    func songAnalysis(id: String) async throws -> SongAnalysis? {
        try await call("song_analysis", ["id": id], as: SongAnalysis?.self)
    }

    func castSource(for song: Song) async throws -> CastSource {
        var args: [String: Any] = ["id": song.id]
        if let suffix = song.suffix { args["suffix"] = suffix }
        if let bitRate = song.bitRate { args["bitRate"] = bitRate }
        if let coverArt = song.coverArt { args["coverArt"] = coverArt }
        return try await call("cast_url", args)
    }
    func songBands(id: String) async throws -> SongBands? {
        try await call("song_bands", ["id": id], as: SongBands?.self)
    }

    func lyrics(for song: Song) async throws -> SongLyrics {
        var args: [String: Any] = ["id": song.id, "title": song.title]
        if let artist = song.artist { args["artist"] = artist }
        if let album = song.album { args["album"] = album }
        if let duration = song.duration { args["duration"] = duration }
        return try await call("lyrics", args)
    }
    func saveGeneratedLyrics(songId: String, lines: [LyricLine]) async throws {
        try await run("save_generated_lyrics", ["id": songId, "lines": lines.map { ["time": $0.time, "text": $0.text] as [String: Any] }])
    }
}

extension SmartRule {
    /// As a JSON object, for passing to the engine.
    var jsonObject: [String: Any] {
        let data = (try? JSONEncoder().encode(self)) ?? Data("{}".utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
