import XCTest
@testable import Veyra

/// The player's queue handling against a fake engine (the audio itself is
/// AVPlayer's business; the songs here point at URLs that never load).
@MainActor
final class PlayerTests: XCTestCase {
    private func songs(_ ids: String...) -> [Song] {
        ids.map { Song(id: $0, title: $0, streamUrl: "https://example.invalid/\($0)") }
    }

    /// Lets the player's engine calls finish.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }

    func testAlbumsPlayInOrderFromTheTappedSong() async {
        let player = Player(service: FakeMusicService(), system: false)
        player.play(songs("a", "b", "c"), startAt: 1, from: .album)
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(player.queue.map(\.id), ["a", "b", "c"])
        XCTAssertFalse(player.shuffle)
    }

    func testACycleStartsWithTheTappedSongAndMarksItPlayed() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b", "c", "d"), startAt: 2, from: .cycle("playlist:p"))
        await settle()
        XCTAssertEqual(player.current?.id, "c")
        XCTAssertEqual(player.state.cycleKey, "playlist:p")
        XCTAssertTrue(fake.calls.contains("cyclePlayed c"))
    }

    func testEveryCycleSongPlaysOnceThenANewCycleBegins() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b", "c"), from: .cycle("smart:1"))
        await settle()
        var heard = [player.current!.id]
        for _ in 0..<5 {
            player.next()
            await settle()
            heard.append(player.current!.id)
        }
        XCTAssertEqual(Set(heard.prefix(3)), ["a", "b", "c"], "first cycle: each once")
        XCTAssertEqual(Set(heard.suffix(3)), ["a", "b", "c"], "second cycle: each once again")
    }

    func testTheLastSongIsMarkedBeforeTheNextCycleIsAskedFor() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b"), from: .cycle("artist:x"))
        await settle()
        player.next()
        let last = player.current!.id
        player.next()   // straight away, while the last song's mark may be in flight
        await settle()
        let calls = fake.calls
        let mark = calls.firstIndex(of: "cyclePlayed \(last)")!
        let nextCycle = calls.lastIndex { $0.hasPrefix("cycleOrder") }!
        XCTAssertLessThan(mark, nextCycle, "\(calls)")
        XCTAssertEqual(player.queue.count, 2, "a fresh cycle of both songs")
    }

    func testPausingWhileASongLoadsKeepsItPaused() async {
        let player = Player(service: FakeMusicService(), system: false)
        player.play(songs("a", "b"), from: .album)
        player.pause()
        await settle()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.player.rate, 0)
    }

    func testANewQueueWinsOverALateCycleRebuild() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b", "c"), from: .cycle("library:all"))
        // Before the cycle's order comes back, an album is chosen.
        player.play(songs("x", "y"), from: .album)
        await settle()
        XCTAssertEqual(player.queue.map(\.id), ["x", "y"])
        XCTAssertNil(player.state.cycleKey)
    }

    func testShuffleOffInACyclePlaysTheCollectionInOrder() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b", "c", "d"), startAt: 2, from: .cycle("playlist:q"))
        await settle()
        player.setShuffle(false)
        XCTAssertEqual(player.queue.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(player.current?.id, "c")
        player.setShuffle(true)
        await settle()
        XCTAssertEqual(player.current?.id, "c")
        XCTAssertEqual(player.state.cycleKey, "playlist:q")
    }
}
