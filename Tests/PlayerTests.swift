import AVFoundation
import XCTest
@testable import Veyra

/// The player's queue handling against a fake engine (the audio itself is
/// AVPlayer's business; the songs here point at URLs that never load).
@MainActor
final class PlayerTests: XCTestCase {
    /// Songs backed by real (silent, 3 s) WAV files, so AVPlayer can load them.
    private func songs(_ ids: String...) -> [Song] {
        ids.map { id in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("veyra-test-\(id).wav")
            if !FileManager.default.fileExists(atPath: url.path) { try? Self.silentWAV(seconds: 3).write(to: url) }
            return Song(id: id, title: id, localPath: url.path)
        }
    }

    private static func silentWAV(seconds: Int) -> Data {
        let rate: UInt32 = 44_100
        let dataSize = UInt32(seconds) * rate * 4
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataSize)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(2); u32(rate); u32(rate * 4); u16(4); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }

    /// Lets the player's engine calls finish.
    private func settle(_ ms: Int = 50) async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(ms))
    }

    /// Waits until the current song has finished getting ready.
    private func loaded(_ player: Player) async {
        for _ in 0..<200 where player.isLoading {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(player.isLoading, "the song never finished loading")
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
        // Marks are slow: without waiting for them, the order would be asked
        // for (and answered) first.
        fake.markDelay = .milliseconds(150)
        player.next()
        let last = player.current!.id
        player.next()   // straight away, while the last song's mark is in flight
        // (Not a fixed wait: a busy CI machine can take seconds.)
        for _ in 0..<100 where fake.calls.filter({ $0.hasPrefix("cycleOrder") }).count < 2 { await settle() }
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
        XCTAssertTrue(player.isLoading)
        player.pause()
        await loaded(player)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.player.rate, 0, "the loaded song mustn't start")
    }

    func testPressingPlayWhileASongLoadsStartsIt() async {
        let player = Player(service: FakeMusicService(), system: false)
        player.play(songs("a"), from: .album)
        player.pause()
        player.resume()
        await loaded(player)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.player.rate, 1)
    }

    private func interruption(_ type: AVAudioSession.InterruptionType, resume: Bool = false) {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if type == .ended {
            info[AVAudioSessionInterruptionOptionKey] = resume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
        }
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
                                        object: AVAudioSession.sharedInstance(), userInfo: info)
    }

    func testPlayingCarriesOnAfterACall() async {
        let player = Player(service: FakeMusicService(), system: false)
        player.play(songs("a"), from: .album)
        await loaded(player)
        interruption(.began)
        XCTAssertFalse(player.isPlaying)
        interruption(.ended, resume: true)
        await settle()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.player.rate, 1)
    }

    func testPausedBeforeACallStaysPausedAfterIt() async {
        let player = Player(service: FakeMusicService(), system: false)
        player.play(songs("a"), from: .album)
        await loaded(player)
        player.pause()
        interruption(.began)
        interruption(.ended, resume: true)
        await settle()
        XCTAssertFalse(player.isPlaying)
    }

    func testPausingDuringACallStaysPausedAfterIt() async {
        let player = Player(service: FakeMusicService(), system: false)
        player.play(songs("a"), from: .album)
        await loaded(player)
        interruption(.began)
        player.pause()
        interruption(.ended, resume: true)
        await settle()
        XCTAssertFalse(player.isPlaying)
    }

    func testTurningShuffleOnMarksTheSongPlayingAsPlayed() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b", "c", "d"), from: .cycle("playlist:m"))
        await settle()
        // Out of the cycle, skip to a song the cycle hasn't played...
        player.setShuffle(false)
        let unplayed = player.queue.firstIndex { !fake.calls.contains("cyclePlayed \($0.id)") }!
        let song = player.queue[unplayed].id
        player.skip(to: unplayed)
        XCTAssertFalse(fake.calls.contains("cyclePlayed \(song)"), "not marked while out of the cycle")
        // ...then back into the cycle: it's playing, so it counts.
        player.setShuffle(true)
        await settle()
        XCTAssertEqual(player.current?.id, song)
        XCTAssertTrue(fake.calls.contains("cyclePlayed \(song)"))
    }

    func testALateShuffleRebuildDoesNotUndoShuffleOff() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b", "c"), from: .cycle("playlist:n"))
        await settle()
        player.setShuffle(false)
        fake.orderDelay = .milliseconds(150)
        player.setShuffle(true)    // asks the engine (slowly)...
        player.setShuffle(false)   // ...and the listener changes their mind
        await settle(400)
        XCTAssertFalse(player.shuffle)
        XCTAssertNil(player.state.cycleKey)
    }

    func testALateEndOfCycleDoesNotOverrideGoingBack() async {
        let fake = FakeMusicService()
        fake.simulateCycles = true
        let player = Player(service: fake, system: false)
        player.play(songs("a", "b"), from: .cycle("smart:9"))
        await settle()
        player.next()
        await settle()
        let second = player.current!.id
        fake.orderDelay = .milliseconds(150)
        player.next()       // end of the cycle: the next one is asked for (slowly)
        player.previous()   // meanwhile, back to the first song
        await settle(400)
        XCTAssertNotEqual(player.current?.id, second)
        XCTAssertEqual(player.queue.count, 2, "the old cycle, not a new one")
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
