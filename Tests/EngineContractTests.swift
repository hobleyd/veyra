import XCTest
@testable import Veyra

/// The typed service against the real Rust engine (no server): every offline
/// call decodes, so the Swift models and the engine's JSON agree.
final class EngineContractTests: XCTestCase {
    private var dir: URL!
    private var service: EngineMusicService!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("veyra-contract-\(UUID().uuidString)")
        service = EngineMusicService(engine: Engine(dataDir: dir))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testOfflineCallsDecode() async throws {
        let settings = try await service.settings()
        XCTAssertFalse(settings.configured)
        XCTAssertTrue(settings.levelling)
        let lists = try await service.smartLists()
        XCTAssertTrue(lists.contains { $0.name == "80s" && $0.rule.fromYear == 1980 })
        let storage = try await service.storage()
        XCTAssertEqual(storage.songs, 0)
        let items = try await service.syncItems(kind: nil)
        let playlists = try await service.libraryItems(kind: "playlist")
        let albums = try await service.libraryAlbums(artistId: nil)
        let artists = try await service.libraryArtists()
        let songs = try await service.librarySongs()
        XCTAssertTrue(items.isEmpty && playlists.isEmpty && albums.isEmpty && artists.isEmpty && songs.isEmpty)
        let status = try await service.syncStatus()
        XCTAssertFalse(status.running)
        let analysis = try await service.songAnalysis(id: "nothing")
        XCTAssertNil(analysis)
    }

    func testSettingsRoundTrip() async throws {
        try await service.setMaxBitrate(192)
        try await service.setLevelling(false)
        let s = try await service.settings()
        XCTAssertEqual(s.maxBitrate, 192)
        XCTAssertFalse(s.levelling)
    }

    func testSmartListsSaveAndDelete() async throws {
        let id = try await service.saveSmartList(id: nil, name: "Rock", rule: SmartRule(genres: ["Rock"], limit: 200))
        var lists = try await service.smartLists()
        XCTAssertEqual(lists.first { $0.id == id }?.description, "Rock · up to 200 songs")
        try await service.deleteSmartList(id: id)
        lists = try await service.smartLists()
        XCTAssertFalse(lists.contains { $0.id == id })
    }

    func testCyclesThroughTheEngine() async throws {
        let ids = ["a", "b", "c"]
        let first = try await service.cycleOrder(collection: "playlist:t", songIds: ids, start: "b")
        XCTAssertEqual(first.order.first, "b")
        XCTAssertEqual(Set(first.order), Set(ids))
        try await service.cyclePlayed(collection: "playlist:t", songId: "b")
        let rest = try await service.cycleOrder(collection: "playlist:t", songIds: ids, start: nil)
        XCTAssertEqual(Set(rest.order), ["a", "c"])
    }

    func testGeneratedLyricsRoundTrip() async throws {
        let lines = [LyricLine(time: 1.5, text: "Uh huh"), LyricLine(time: 4, text: "")]
        try await service.saveGeneratedLyrics(songId: "s1", lines: lines)
        // (Saved, so this doesn't go to the network.)
        let song = try JSONDecoder().decode(Song.self, from: Data(#"{"id":"s1","title":"Atomic"}"#.utf8))
        let saved = try await service.lyrics(for: song)
        XCTAssertEqual(saved, SongLyrics(source: .generated, lines: lines))
    }

    func testServerCallsSayWhatsMissing() async {
        do {
            _ = try await service.artists()
            XCTFail("no server configured")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Settings"))
        }
    }
}
