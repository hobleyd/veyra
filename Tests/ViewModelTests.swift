import XCTest
@testable import Veyra

@MainActor
final class SettingsModelTests: XCTestCase {
    func testNormalisesTheAddress() {
        XCTAssertEqual(SettingsModel.normalised(" airsonic.example.com/ "), "https://airsonic.example.com")
        XCTAssertEqual(SettingsModel.normalised("http://192.168.18.7:4040"), "http://192.168.18.7:4040")
        XCTAssertEqual(SettingsModel.normalised(""), "")
    }

    func testSaveAndTestStoresConfiguresAndReports() async {
        let fake = FakeMusicService()
        var stored: ServerSettings?
        var configured: ServerSettings?
        let model = SettingsModel(service: fake, initial: ServerSettings(url: "music.example", username: " dave ", password: "pw"),
                                  store: { stored = $0 }, configure: { configured = $0 })
        XCTAssertTrue(model.hasChanges == false)
        await model.saveAndTest()
        XCTAssertEqual(stored?.url, "https://music.example")
        XCTAssertEqual(configured?.username, "dave")
        XCTAssertEqual(model.result?.ok, true)
        XCTAssertEqual(model.result?.message, "Connected (Subsonic API 1.15.0)")
        XCTAssertFalse(model.testing)
    }

    func testAFailedTestShowsTheReason() async {
        let fake = FakeMusicService()
        fake.pingResult = .failure(FakeMusicService.Failure(errorDescription: "Wrong username or password."))
        let model = SettingsModel(service: fake, initial: ServerSettings(url: "https://m", username: "u", password: "p"),
                                  store: { _ in }, configure: { _ in })
        await model.saveAndTest()
        XCTAssertEqual(model.result?.ok, false)
        XCTAssertEqual(model.result?.message, "Wrong username or password.")
    }

    func testLoadsQualityAndLevelling() async {
        let fake = FakeMusicService()
        fake.engineSettings.maxBitrate = 192
        fake.engineSettings.levelling = false
        let model = SettingsModel(service: fake, store: { _ in }, configure: { _ in })
        await model.load()
        XCTAssertEqual(model.maxBitrate, 192)
        XCTAssertFalse(model.levelling)
        await model.setMaxBitrate(128)
        XCTAssertTrue(fake.calls.contains("setMaxBitrate 128"))
    }
}

@MainActor
final class AlbumPagerModelTests: XCTestCase {
    private func page(_ range: Range<Int>) -> [Album] { range.map { Album(id: "a\($0)") } }

    func testPagesUntilAShortPage() async {
        let fake = FakeMusicService()
        fake.albumPages = [page(0..<60), page(60..<90)]
        let pager = AlbumPagerModel(type: .newest, service: fake)
        await pager.more()
        XCTAssertEqual(pager.albums.count, 60)
        XCTAssertFalse(pager.done)
        await pager.more()
        XCTAssertEqual(pager.albums.count, 90)
        XCTAssertTrue(pager.done)
        await pager.more()
        XCTAssertEqual(fake.calls.filter { $0.hasPrefix("albumList") }.count, 2, "no request once done")
    }

    func testGenreListsAskByGenre() async {
        let fake = FakeMusicService()
        let pager = AlbumPagerModel(type: .alphabeticalByName, genre: "Rock", service: fake)
        await pager.more()
        XCTAssertEqual(fake.calls.first, "albumList alphabeticalByName Rock 0")
    }

    func testRefreshSyncedUpdatesBadgesWithoutLosingPages() async {
        let fake = FakeMusicService()
        fake.albumPages = [page(0..<60), page(60..<70)]
        let pager = AlbumPagerModel(type: .newest, service: fake)
        await pager.more()
        await pager.more()
        fake.syncItemsResult = [.make(id: 9, ref: "a65")]
        await pager.refreshSynced()
        XCTAssertEqual(pager.albums.count, 70)
        XCTAssertEqual(pager.albums.first { $0.id == "a65" }?.synced, 9)
        XCTAssertNil(pager.albums.first?.synced)
    }

    func testRandomStopsAtItsLimit() async {
        let fake = FakeMusicService()
        fake.albumPages = [page(0..<60), page(60..<120), page(120..<180)]
        let pager = AlbumPagerModel(type: .random, service: fake)
        await pager.more()
        await pager.more()
        XCTAssertTrue(pager.done)
    }
}

@MainActor
final class SearchModelTests: XCTestCase {
    func testEmptyQueryClearsWithoutSearching() async {
        let fake = FakeMusicService()
        let model = SearchModel(service: fake, debounce: .zero)
        model.query = "   "
        await model.search()
        XCTAssertNil(model.results)
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testSearchesTheTrimmedQuery() async {
        let fake = FakeMusicService()
        fake.searchResult = SearchResults(artists: [], albums: [Album(id: "x")], songs: [])
        let model = SearchModel(service: fake, debounce: .zero)
        model.query = " blondie "
        await model.search()
        XCTAssertEqual(fake.calls, ["search blondie"])
        XCTAssertEqual(model.results?.albums.count, 1)
        XCTAssertFalse(model.isEmpty)
    }
}

@MainActor
final class SmartListEditorModelTests: XCTestCase {
    func testNeedsSomethingToDrawFrom() {
        let model = SmartListEditorModel(service: FakeMusicService())
        XCTAssertFalse(model.isValid)
        model.setDecade(1980)
        XCTAssertTrue(model.isValid)
        XCTAssertFalse(model.canSave, "and a name")
        model.name = "80s"
        XCTAssertTrue(model.canSave)
        XCTAssertEqual(model.finalRule.fromYear, 1980)
        XCTAssertEqual(model.finalRule.toYear, 1989)
    }

    func testYearsAreOrderedAndDroppedWhenOff() {
        let model = SmartListEditorModel(rule: SmartRule(fromYear: 1999, toYear: 1990), service: FakeMusicService())
        XCTAssertTrue(model.useYears)
        XCTAssertEqual(model.finalRule.fromYear, 1990)
        XCTAssertEqual(model.finalRule.toYear, 1999)
        model.useYears = false
        XCTAssertNil(model.finalRule.fromYear)
    }

    func testGenresKeepTheServersOrder() async {
        let fake = FakeMusicService()
        fake.genresResult = [Genre(value: "Pop"), Genre(value: "Rock"), Genre(value: "Ska")]
        let model = SmartListEditorModel(service: fake)
        await model.loadGenres()
        model.toggle(genre: "Ska")
        model.toggle(genre: "Pop")
        XCTAssertEqual(model.rule.genres, ["Pop", "Ska"])
        model.toggle(genre: "Pop")
        model.toggle(genre: "Ska")
        XCTAssertNil(model.finalRule.genres)
    }

    func testSavesTheFinalRule() async {
        let fake = FakeMusicService()
        let model = SmartListEditorModel(listId: 7, name: " Rock ", rule: SmartRule(genres: ["Rock"]), service: fake)
        let id = await model.save()
        XCTAssertEqual(id, 7)
        XCTAssertEqual(fake.savedSmartLists.first?.name, "Rock")
        XCTAssertEqual(fake.savedSmartLists.first?.rule.genres, ["Rock"])
    }
}

@MainActor
final class SyncScreenModelTests: XCTestCase {
    func testDescribesItems() {
        XCTAssertEqual(SyncScreenModel.detail(.make(id: 1, ref: "a", songs: 20, downloaded: 12, bytes: 0)), "Album · 12 of 20")
        XCTAssertEqual(SyncScreenModel.detail(.make(id: 1, kind: "smart", ref: "3", songs: 5, downloaded: 5, bytes: 5_000_000)),
                       "Smart list · 5 songs · 5 MB")
        XCTAssertEqual(SyncScreenModel.detail(.make(id: 1, ref: "a", songs: 0, downloaded: 0)), "Album · waiting for the next sync")
        XCTAssertEqual(SyncScreenModel.detail(.make(id: 1, kind: "playlist", ref: "p", error: "boom")), "Playlist · boom")
    }

    func testDescribesDamage() {
        let song = Song(id: "s", title: "S")
        XCTAssertEqual(SyncScreenModel.damage(DamagedSong(song: song, decoded: 0.55)), "Only the first 55% plays")
        XCTAssertEqual(SyncScreenModel.damage(DamagedSong(song: song, decoded: 0)), "Won't play at all")
    }

    func testRemoveAllReloads() async {
        let fake = FakeMusicService()
        fake.syncItemsResult = [.make(id: 1, ref: "a")]
        let model = SyncScreenModel(service: fake)
        await model.reload()
        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.storage?.songs, 3)
        fake.syncItemsResult = []
        await model.removeAll()
        XCTAssertTrue(fake.calls.contains("removeAllDownloads"))
        XCTAssertTrue(model.items.isEmpty)
    }
}

final class WaveformScalingTests: XCTestCase {
    private func level(_ db: Double) -> UInt8 { UInt8(((db + 60) / 60 * 255).rounded()) }

    func testLoudestSliceIsFullHeightAndQuietEndNearTheBottom() {
        // A compressed master: everything within 6 dB. The minimum 9 dB range
        // still spreads it out.
        let wave = (0..<100).map { level(-12 + 6 * Double($0 % 2)) }
        let h = WaveformScrubber.heights(wave)
        XCTAssertEqual(h.max()!, 1, accuracy: 1e-9)
        XCTAssertEqual(h.min()!, 1 - 6.0 / 9.0, accuracy: 0.02)
    }

    func testDynamicSongsUseAtMost30Decibels() {
        var wave = [UInt8](repeating: level(-10), count: 90)
        wave += [UInt8](repeating: level(-55), count: 10)   // a long, very quiet intro
        let h = WaveformScrubber.heights(wave)
        XCTAssertEqual(h.last!, 0.04, accuracy: 1e-9, "45 dB down is clamped to the floor")
        XCTAssertEqual(h.first!, 1, accuracy: 1e-9)
    }

    func testSilenceAndEmpty() {
        XCTAssertEqual(WaveformScrubber.heights([0, 0]), [0.04, 0.04])
        XCTAssertTrue(WaveformScrubber.heights([]).isEmpty)
    }
}

final class SyncStatusTests: XCTestCase {
    func testPhaseTitles() {
        var s = SyncStatus()
        s.phase = "rechecking"
        s.done = 0
        s.total = 3
        XCTAssertEqual(s.phaseTitle, "Checking damaged songs 1 of 3")
        s.phase = "downloading"
        s.done = 3
        XCTAssertEqual(s.phaseTitle, "Downloading 3 of 3")
    }
}
