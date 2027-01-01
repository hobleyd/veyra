import Metal
import XCTest
@testable import Veyra

final class VisualizerTests: XCTestCase {
    private func bands(ofTone hz: Float) -> Bands {
        var splitter = BandSplitter(sampleRate: 44_100)
        for i in 0..<44_100 { splitter.add(sinf(2 * .pi * hz * Float(i) / 44_100)) }
        return splitter.take()
    }

    func testTonesLandInTheirBand() {
        let low = bands(ofTone: 50), middle = bands(ofTone: 600), high = bands(ofTone: 9_000)
        XCTAssertGreaterThan(low.bass, max(low.mid, low.treble))
        XCTAssertGreaterThan(middle.mid, max(middle.bass, middle.treble))
        XCTAssertGreaterThan(high.treble, max(high.bass, high.mid))
    }

    func testTakingTheLevelsStartsAgain() {
        var splitter = BandSplitter(sampleRate: 44_100)
        for _ in 0..<1_000 { splitter.add(0.5) }
        XCTAssertGreaterThan(splitter.take().bass, 0)
        XCTAssertEqual(splitter.take(), Bands())
    }

    /// Kicks every `gap` seconds over quiet, measured every 20 ms for 10 s.
    private func beats(every gap: Double) -> Int {
        var detector = BeatDetector()
        return (0..<500).filter { i in
            let t = Double(i) * 0.02
            let kick = t.truncatingRemainder(dividingBy: gap) < 0.06
            return detector.isBeat(bass: kick ? 0.4 : 0.05, at: t)
        }.count
    }

    func testFindsEachKick() {
        XCTAssertEqual(Double(beats(every: 0.5)), 20, accuracy: 1)
    }

    func testNeverPulsesMoreThanThreeTimesASecond() {
        XCTAssertLessThanOrEqual(beats(every: 0.1), 30)
    }

    func testSteadySoundAndSilenceHaveNoBeats() {
        var detector = BeatDetector()
        XCTAssertFalse((0..<200).contains { detector.isBeat(bass: 0.3, at: Double($0) * 0.02) })
        detector = BeatDetector()
        XCTAssertFalse((0..<200).contains { detector.isBeat(bass: 0, at: Double($0) * 0.02) })
    }

    func testQuietSongsMoveAsMuchAsLoudOnes() {
        var quiet = Envelope(), loud = Envelope()
        for _ in 0..<60 {
            quiet.advance(toward: 0.05, dt: 1.0 / 60)
            loud.advance(toward: 0.5, dt: 1.0 / 60)
        }
        XCTAssertEqual(quiet.value, loud.value, accuracy: 0.01)
        XCTAssertGreaterThan(quiet.value, 0.9)
    }

    func testBeatsWaitForTheHeadphones() {
        var motion = MusicMotion()
        motion.hear(Bands(bass: 0.05), at: 0, latency: 0.2)
        motion.hear(Bands(bass: 0.5), at: 0.1, latency: 0.2)
        XCTAssertFalse(motion.advance(to: 0.25, dt: 0.1, playing: true))
        XCTAssertTrue(motion.advance(to: 0.31, dt: 0.06, playing: true))
    }

    func testPausingSettles() {
        var motion = MusicMotion()
        motion.hear(Bands(bass: 0.5, mid: 0.5, treble: 0.5), at: 0, latency: 0)
        _ = motion.advance(to: 0.1, dt: 0.1, playing: true)
        XCTAssertGreaterThan(motion.bass.value, 0.5)
        for i in 0..<180 { _ = motion.advance(to: 0.1 + Double(i) / 60, dt: 1.0 / 60, playing: false) }
        XCTAssertLessThan(motion.bass.value, 0.01)
        XCTAssertLessThan(motion.beat, 0.01)
    }

    func testDeckDealsEverythingBeforeRepeating() {
        var deck = ShuffleDeck(count: 20)
        XCTAssertEqual(Set((0..<20).compactMap { _ in deck.deal() }).count, 20)
        XCTAssertNotNil(deck.deal())
        var empty = ShuffleDeck(count: 0)
        XCTAssertNil(empty.deal())
    }

    func testSurpriseNeverRepeatsALook() {
        for look in VisualizerEffect.looks {
            for _ in 0..<20 {
                let next = VisualizerEffect.surprise.forNextPhoto(after: look)
                XCTAssertNotEqual(next, look)
                XCTAssertNotEqual(next, .surprise)
            }
        }
        XCTAssertEqual(VisualizerEffect.tunnel.forNextPhoto(after: .tunnel), .tunnel)
    }

    func testSquaresMixUpThePhotoThenPutItBack() {
        for beats in [true, false] {
            var squares = SquareShuffle()
            var furthest = 0.0, timesWhole = 0, wasWhole = true
            for i in 0..<(30 * 60) {
                squares.advance(by: 1.0 / 60, beat: beats && i % 30 == 0, playing: true, moves: 6)
                furthest = max(furthest, squares.position)
                if squares.isWhole, !wasWhole { timesWhole += 1 }
                wasWhole = squares.isWhole
            }
            XCTAssertEqual(furthest, 6)
            XCTAssertGreaterThanOrEqual(timesWhole, 2)
        }
    }

    func testSquaresStayPutWhenPausedOrAtNoStrength() {
        var squares = SquareShuffle()
        for _ in 0..<600 { squares.advance(by: 1.0 / 60, beat: true, playing: true, moves: 0) }
        XCTAssertTrue(squares.isWhole)
        for _ in 0..<600 { squares.advance(by: 1.0 / 60, beat: true, playing: false, moves: 6) }
        XCTAssertTrue(squares.isWhole)
    }

    func testSquaresComeBackWhenStrengthDropsToNothing() {
        var squares = SquareShuffle()
        for _ in 0..<300 { squares.advance(by: 1.0 / 60, beat: true, playing: true, moves: 6) }
        XCTAssertFalse(squares.isWhole)
        for _ in 0..<300 { squares.advance(by: 1.0 / 60, beat: true, playing: true, moves: 0) }
        XCTAssertTrue(squares.isWhole)
    }

    /// Runs Echoes at 60 frames a second with a beat every `gap` frames (0 for
    /// none) until it could give way to the next photo. Returns how long that
    /// took, and the frames in which rings set off.
    private func runEchoes(gap: Int, hold: Double) -> (swirl: EchoSwirl, seconds: Double, starts: [Int]) {
        var swirl = EchoSwirl(direction: -1)
        var starts: [Int] = [], frame = 0
        while Double(frame) / 60 < hold || !swirl.isFinished, frame < 7_200 {
            let wasStill = swirl.position == swirl.position.rounded()
            swirl.advance(by: 1.0 / 60, beat: gap > 0 && frame % gap == 0, pulse: 0.5, hold: hold, strength: 0.7, playing: true)
            if wasStill, swirl.position > swirl.positionBefore { starts.append(frame) }
            XCTAssertLessThanOrEqual(swirl.drift, 0)
            frame += 1
        }
        return (swirl, Double(frame) / 60, starts)
    }

    func testEchoesEndsUprightInTimeWhateverTheMusic() {
        for hold in [5.0, 10, 20, 30, 60] {
            for gap in [0, 21, 30, 40, 55] {
                let run = runEchoes(gap: gap, hold: hold)
                XCTAssertLessThan(run.seconds, hold + SlideClock.beatPatience, "beat every \(gap) frames, \(hold) s")
                XCTAssertGreaterThanOrEqual(run.swirl.position, 8)
                XCTAssertEqual(run.swirl.position.truncatingRemainder(dividingBy: 8), 0)
            }
        }
    }

    func testEchoesTurnsOnTheBeat() {
        // 120 and 90 beats a minute. Rings move from the frame after a beat.
        for gap in [30, 40] {
            let starts = runEchoes(gap: gap, hold: 20).starts
            XCTAssertGreaterThanOrEqual(starts.count, 16)
            XCTAssertTrue(starts.allSatisfy { $0 % gap == 1 }, "\(starts)")
        }
    }

    func testEchoesGoesEitherWay() {
        XCTAssertEqual(Set((0..<200).map { _ in EchoSwirl().direction }), [1, -1])
    }

    func testEchoesKeepsThePhotoStillWhenPausedOrGentle() {
        var swirl = EchoSwirl(direction: 1)
        swirl.advance(by: 1, beat: true, pulse: 1, hold: 10, strength: 0.7, playing: false)
        XCTAssertEqual(swirl.position, 0)
        swirl.advance(by: 1, beat: true, pulse: 1, hold: 10, strength: 0.1, playing: true)
        XCTAssertEqual(swirl.position, 0)
        XCTAssertGreaterThan(swirl.drift, 0)
        XCTAssertTrue(swirl.isFinished)
    }

    /// A clock with its first photo up.
    private func startedClock() -> SlideClock {
        var clock = SlideClock()
        XCTAssertEqual(clock.advance(by: 0.1, hold: 8, beat: false, playing: false, nextReady: true), .fadeStarted)
        XCTAssertEqual(clock.advance(by: 1.6, hold: 8, beat: false, playing: false, nextReady: false), .fadeFinished)
        return clock
    }

    func testPhotosChangeOnTheBeat() {
        var clock = startedClock()
        XCTAssertEqual(clock.advance(by: 7, hold: 8, beat: true, playing: true, nextReady: true), .none)
        XCTAssertEqual(clock.advance(by: 1.5, hold: 8, beat: false, playing: true, nextReady: true), .none)
        XCTAssertEqual(clock.advance(by: 0.1, hold: 8, beat: true, playing: true, nextReady: true), .fadeStarted)
    }

    func testPhotosChangeWithoutABeatEventually() {
        var clock = startedClock()
        XCTAssertEqual(clock.advance(by: 10.1, hold: 8, beat: false, playing: true, nextReady: true), .fadeStarted)
    }

    func testPhotosHoldWhilePausedOrLoading() {
        var clock = startedClock()
        XCTAssertEqual(clock.advance(by: 60, hold: 8, beat: false, playing: false, nextReady: true), .none)
        XCTAssertEqual(clock.advance(by: 60, hold: 8, beat: true, playing: true, nextReady: false), .none)
        XCTAssertEqual(clock.advance(by: 0.1, hold: 8, beat: false, playing: true, nextReady: true), .fadeStarted)
    }

    /// Catches a shader that doesn't build into the app, and a Swift/Metal
    /// mismatch in the uniforms.
    @MainActor
    func testRendererStarts() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU here") }
        XCTAssertNoThrow(try VisualizerRenderer.Pipelines(device: device))
        XCTAssertEqual(MemoryLayout<VisualizerUniforms>.size, 21 * MemoryLayout<Float>.size)
    }

    @MainActor
    func testSongMatchesTakeTurnsWithRandomPhotos() {
        XCTAssertEqual(PhotoSource.mixed(["m1", "m2", "r1"], ["r1", "r2", "r3", "r4"]), ["m1", "r2", "m2", "r3", "r1", "r4"])
        XCTAssertEqual(PhotoSource.mixed([], ["r1"]), ["r1"])
    }
}
