import XCTest
@testable import Veyra

/// A seeded generator so shuffles are repeatable.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

private func songs(_ ids: String...) -> [Song] { ids.map { Song(id: $0, title: $0) } }
private func ids(_ q: PlayQueue) -> [String] { q.items.map(\.id) }

final class PlayQueueTests: XCTestCase {
    private var rng = Seeded(state: 42)

    func testReplaceStartsAtTheChosenSong() {
        var q = PlayQueue()
        XCTAssertTrue(q.replace(with: songs("a", "b", "c"), startAt: 1))
        XCTAssertEqual(q.current?.id, "b")
        XCTAssertEqual(ids(q), ["a", "b", "c"])
    }

    func testReplaceSkipsUnplayableAndKeepsThePosition() {
        var q = PlayQueue()
        q.replace(with: songs("a", "x", "b", "c"), startAt: 2, isPlayable: { $0.id != "x" })
        XCTAssertEqual(ids(q), ["a", "b", "c"])
        XCTAssertEqual(q.current?.id, "b")
    }

    func testReplaceWithNothingPlayableChangesNothing() {
        var q = PlayQueue()
        q.replace(with: songs("a"))
        XCTAssertFalse(q.replace(with: songs("x"), isPlayable: { _ in false }))
        XCTAssertEqual(ids(q), ["a"])
    }

    func testDuplicatesAreTrackedByPosition() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "a", "c"), startAt: 2)
        XCTAssertEqual(q.index, 2, "the second copy of a, not the first")
    }

    func testShuffledStartKeepsTheTappedSongFirst() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c", "d", "e"), startAt: 3, shuffled: true, using: &rng)
        XCTAssertEqual(q.current?.id, "d")
        XCTAssertEqual(q.index, 0)
        XCTAssertEqual(Set(ids(q)), ["a", "b", "c", "d", "e"])
    }

    func testAdvanceStopsAtTheEndUnlessRepeatingAll() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b"))
        XCTAssertTrue(q.advance())
        XCTAssertFalse(q.advance())
        XCTAssertEqual(q.current?.id, "b")
        q.repeatMode = .all
        XCTAssertTrue(q.advance())
        XCTAssertEqual(q.current?.id, "a")
    }

    func testBackStopsAtTheStart() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b"), startAt: 1)
        XCTAssertTrue(q.back())
        XCTAssertFalse(q.back())
        XCTAssertEqual(q.current?.id, "a")
    }

    func testShuffleOnKeepsCurrentFirstAndOffRestoresOrder() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c", "d", "e"), startAt: 2)
        q.setShuffle(true, using: &rng)
        XCTAssertEqual(q.current?.id, "c")
        XCTAssertEqual(q.index, 0)
        q.setShuffle(false, using: &rng)
        XCTAssertEqual(ids(q), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(q.current?.id, "c")
        XCTAssertEqual(q.index, 2)
    }

    func testRemovedSongsDontComeBackWhenShuffleIsTurnedOff() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c", "d"))
        q.setShuffle(true, using: &rng)
        let victim = q.items.firstIndex { $0.id == "c" }!
        _ = q.remove(at: [victim])
        q.setShuffle(false, using: &rng)
        XCTAssertEqual(ids(q), ["a", "b", "d"])
    }

    func testRemovingBeforeCurrentKeepsCurrent() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c"), startAt: 2)
        XCTAssertEqual(q.remove(at: [0]), .currentKept)
        XCTAssertEqual(q.current?.id, "c")
    }

    func testRemovingCurrentMovesToTheNext() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c"), startAt: 1)
        XCTAssertEqual(q.remove(at: [1]), .currentReplaced)
        XCTAssertEqual(q.current?.id, "c")
    }

    func testRemovingTheLastCurrentSongReachesTheEnd() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c"), startAt: 2)
        XCTAssertEqual(q.remove(at: [2]), .reachedEnd)
        XCTAssertEqual(q.current?.id, "b")
    }

    func testRemovingEverythingEmpties() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b"))
        XCTAssertEqual(q.remove(at: [0, 1]), .emptied)
        XCTAssertTrue(q.isEmpty)
        XCTAssertNil(q.current)
    }

    func testMoveFollowsTheCurrentSongAndSticksThroughShuffle() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c", "d"), startAt: 1)
        q.move(from: [1], to: 4)
        XCTAssertEqual(ids(q), ["a", "c", "d", "b"])
        XCTAssertEqual(q.current?.id, "b")
        q.setShuffle(true, using: &rng)
        q.setShuffle(false, using: &rng)
        XCTAssertEqual(ids(q), ["a", "c", "d", "b"], "the reorder survives a shuffle round trip")
    }

    func testMoveWithDuplicatesFollowsThePlayingCopy() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "a"), startAt: 2)
        q.move(from: [2], to: 0)
        XCTAssertEqual(q.index, 0)
    }

    func testPlayNextGoesAfterCurrentAndStaysThereWithoutShuffle() {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c"))
        q.insertNext(Song(id: "n", title: "n"))
        XCTAssertEqual(ids(q), ["a", "n", "b", "c"])
        q.setShuffle(true, using: &rng)
        q.setShuffle(false, using: &rng)
        XCTAssertEqual(ids(q), ["a", "n", "b", "c"])
    }

    func testAppendToEmptyStartsAQueue() {
        var q = PlayQueue()
        q.append(songs("a", "b"))
        XCTAssertEqual(q.current?.id, "a")
    }

    func testRoundTripsThroughJSON() throws {
        var q = PlayQueue()
        q.replace(with: songs("a", "b", "c"), startAt: 1, shuffled: true, using: &rng)
        q.repeatMode = .one
        let back = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(q))
        XCTAssertEqual(back, q)
        XCTAssertTrue(back.isValid)
    }
}
