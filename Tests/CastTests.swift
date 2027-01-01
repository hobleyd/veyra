import XCTest
@testable import Veyra

final class CastMessagesTests: XCTestCase {
    func testSplitLosesNothingAndCutsNoCharacter() {
        let text = String(repeating: "né — 🎵 words ", count: 200)
        for size in [4, 7, 100, 10_000] {
            let pieces = CastMessages.split(text, size: size)
            XCTAssertEqual(pieces.joined(), text)
            XCTAssertTrue(pieces.allSatisfy { $0.utf8.count <= size })
        }
    }

    func testPartsFitInACastMessageAndGoBackTogether() throws {
        let photo = String(repeating: "ab/+\"\\", count: 30_000)
        let parts = CastMessages.parts(of: ["type": "photo", "jpeg": photo], id: 7)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.utf8.count < 65_536 })
        var whole = ""
        for (i, part) in parts.enumerated() {
            let p = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(part.utf8)) as? [String: Any])
            XCTAssertEqual(p["i"] as? Int, i)
            XCTAssertEqual(p["n"] as? Int, parts.count)
            whole += try XCTUnwrap(p["d"] as? String)
        }
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(whole.utf8)) as? [String: Any])
        XCTAssertEqual(message["jpeg"] as? String, photo)
    }
}

final class CastQueueTests: XCTestCase {
    private func songs(_ ids: [String]) -> [Song] { ids.map { Song(id: $0, title: $0) } }

    private func queue(_ ids: [String], at index: Int = 0, repeating mode: RepeatMode = .off) -> PlayQueue {
        var q = PlayQueue()
        q.replace(with: songs(ids), startAt: index)
        q.repeatMode = mode
        return q
    }

    func testUpcomingFollowsRepeat() {
        XCTAssertEqual(queue(["a", "b", "c"], at: 1).upcoming(5).map(\.id), ["b", "c"])
        XCTAssertEqual(queue(["a", "b", "c"], at: 1, repeating: .all).upcoming(5).map(\.id), ["b", "c", "a", "b", "c"])
        XCTAssertEqual(queue(["a", "b"], repeating: .one).upcoming(3).map(\.id), ["a", "a", "a"])
        XCTAssertTrue(PlayQueue().upcoming(5).isEmpty)
    }

    func testStepsFindsWhereTheTVHasGot() {
        let q = queue(["a", "b", "a", "c"])
        XCTAssertEqual(q.steps(to: "a", moved: false), 0)
        XCTAssertEqual(q.steps(to: "a", moved: true), 2, "the same song again, later on")
        XCTAssertEqual(q.steps(to: "c", moved: true), 3)
        XCTAssertNil(q.steps(to: "x", moved: true))
        XCTAssertEqual(queue(["a", "b"], at: 1, repeating: .all).steps(to: "a", moved: true), 1)
        XCTAssertEqual(queue(["a", "b"], repeating: .one).steps(to: "a", moved: true), 0)
    }

    func testQueueChanges() {
        let wants = songs((0..<30).map(String.init))
        let has = wants.map(\.id)
        XCTAssertEqual(CastQueueChange.between(has: has, wants: wants), .none)
        XCTAssertEqual(CastQueueChange.between(has: Array(has.prefix(20)), wants: wants), .none, "enough for now")
        XCTAssertEqual(CastQueueChange.between(has: Array(has.prefix(10)), wants: wants), .append(Array(wants[10...])))
        XCTAssertEqual(CastQueueChange.between(has: ["0", "9"], wants: songs(["0", "1"])), .replaceRest(songs(["1"])))
        XCTAssertEqual(CastQueueChange.between(has: ["0", "1"], wants: songs(["0"])), .replaceRest([]), "the rest was removed")
    }
}

@MainActor
final class RemotePlayerTests: XCTestCase {
    private final class FakeTV: RemotePlayer {
        var time = 0.0
        var isLoaded = false
        var did: [String] = []
        func load(at seconds: Double) { isLoaded = true; did.append("load \(Int(seconds))") }
        func play() { did.append("play") }
        func pause() { did.append("pause") }
        func seek(to seconds: Double) { did.append("seek \(Int(seconds))") }
        func stop() { isLoaded = false; did.append("stop") }
        func queueChanged() {}
    }

    private func song(_ id: String) -> Song {
        var s = Song(id: id, title: id)
        s.duration = 200
        s.streamUrl = "http://127.0.0.1:1/\(id).mp3"
        return s
    }

    func testTheTVPlaysAndThePhoneFollows() {
        let player = Player(service: FakeMusicService(), system: false)
        let tv = FakeTV()
        player.connect(tv)
        player.play([song("a"), song("b"), song("c")], from: .album)
        XCTAssertEqual(tv.did, ["load 0"])
        XCTAssertNil(player.player.currentItem, "the phone stays silent")
        player.pause()
        player.resume()
        player.seek(to: 50)
        XCTAssertEqual(tv.did, ["load 0", "pause", "play", "seek 50"])

        // Asleep while the TV played two more.
        player.remoteMoved(to: "c", moved: true)
        XCTAssertEqual(player.current?.id, "c")
        XCTAssertEqual(tv.did.count, 4, "it's already playing it")
        player.remoteTick(30, playing: true)
        XCTAssertEqual(player.elapsed, 30)

        player.disconnectRemote()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.elapsed, 30, "ready to carry on from here")
        XCTAssertEqual(player.current?.id, "c")
    }
}
