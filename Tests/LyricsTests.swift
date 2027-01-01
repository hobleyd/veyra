import XCTest
@testable import Veyra

final class LyricTimingTests: XCTestCase {
    private func word(_ text: String, _ start: Double, _ end: Double, _ confidence: Double = 0.9) -> HeardWord {
        HeardWord(text: text, start: start, end: end, confidence: confidence)
    }

    func testShowsTheLineBeingSung() {
        let lines = [LyricLine(time: 5, text: "One"), LyricLine(time: 8, text: ""), LyricLine(time: 12, text: "Two")]
        XCTAssertNil(LyricTiming.line(at: 4.9, in: lines))
        XCTAssertEqual(LyricTiming.line(at: 5, in: lines)?.text, "One")
        XCTAssertNil(LyricTiming.line(at: 9, in: lines))
        XCTAssertEqual(LyricTiming.line(at: 21, in: lines)?.text, "Two")
        XCTAssertNil(LyricTiming.line(at: 23, in: lines))
    }

    func testBreathsStartNewLines() {
        let lines = LyricTiming.lines(from: [
            word("Your", 1, 1.3), word(" hair", 1.4, 2), word("Tonight", 3.5, 4), word("Atomic", 10, 11),
        ])
        XCTAssertEqual(lines, [
            LyricLine(time: 1, text: "Your hair"), LyricLine(time: 3.5, text: "Tonight"),
            LyricLine(time: 5, text: ""), LyricLine(time: 10, text: "Atomic"), LyricLine(time: 12, text: ""),
        ])
    }

    func testLongLinesAreSplitAndDoubtfulWordsDropped() {
        let many = (0..<30).map { word("word", Double($0) * 0.3, Double($0) * 0.3 + 0.25) }
        XCTAssertTrue(LyricTiming.lines(from: many).allSatisfy { $0.text.count <= 40 })
        XCTAssertEqual(LyricTiming.lines(from: [word("mumble", 1, 2, 0.1), word(" ", 2, 3)]), [])
    }
}

@MainActor
final class LyricsModelTests: XCTestCase {
    private func song(file: Bool) throws -> Song {
        let url = file ? "file:///nowhere/a.mp3" : "https://m.example/a.mp3"
        return try JSONDecoder().decode(Song.self, from: Data(#"{"id":"s1","title":"Atomic","streamUrl":"\#(url)"}"#.utf8))
    }

    func testFoundLyricsArentGenerated() async throws {
        let fake = FakeMusicService()
        fake.lyricsResult = .success(SongLyrics(source: .lrclib, lines: [LyricLine(time: 1, text: "Oh")]))
        let model = LyricsModel(service: fake) { _, _ in XCTFail("generated"); return [] }
        await model.load(try song(file: true))
        XCTAssertEqual(model.lines.map(\.text), ["Oh"])
        XCTAssertFalse(model.isGenerated)
    }

    func testMissingLyricsAreGeneratedAndSaved() async throws {
        let fake = FakeMusicService()
        let model = LyricsModel(service: fake) { _, _ in [LyricLine(time: 1, text: "Oh")] }
        await model.load(try song(file: true))
        XCTAssertEqual(model.status, .ready)
        XCTAssertTrue(model.isGenerated)
        XCTAssertTrue(fake.calls.contains(#"saveGeneratedLyrics s1 ["Oh"]"#))
    }

    func testStreamsAndFailuresAreNotGeneratedOrSaved() async throws {
        let fake = FakeMusicService()
        let model = LyricsModel(service: fake) { _, _ in throw CancellationError() }
        await model.load(try song(file: false))
        XCTAssertEqual(model.status, .unavailable)
        await model.load(try song(file: true))
        XCTAssertEqual(model.status, .unavailable)
        XCTAssertFalse(fake.calls.contains { $0.hasPrefix("saveGeneratedLyrics") })
    }
}
