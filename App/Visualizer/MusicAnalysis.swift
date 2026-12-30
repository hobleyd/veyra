import Foundation

// How the slideshow hears the music. Plain values with no Apple frameworks,
// so every rule here is unit-tested.

/// Level of the bass, middle and treble (RMS, linear).
struct Bands: Equatable {
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
}

/// Splits samples into three bands with two one-pole filters. Runs on the
/// audio thread, so it's only arithmetic: no allocation, no locks.
struct BandSplitter {
    private let lowK: Float
    private let midK: Float
    private var low: Float = 0
    private var lowMid: Float = 0
    private var sums = Bands()
    private var count: Float = 0

    init(sampleRate: Float) {
        lowK = 1 - expf(-2 * .pi * 150 / sampleRate)
        midK = 1 - expf(-2 * .pi * 2_000 / sampleRate)
    }

    mutating func add(_ sample: Float) {
        low += lowK * (sample - low)
        lowMid += midK * (sample - lowMid)
        let mid = lowMid - low
        let treble = sample - lowMid
        sums.bass += low * low
        sums.mid += mid * mid
        sums.treble += treble * treble
        count += 1
    }

    /// The levels since the last call.
    mutating func take() -> Bands {
        let n = max(1, count)
        let bands = Bands(bass: sqrtf(sums.bass / n), mid: sqrtf(sums.mid / n), treble: sqrtf(sums.treble / n))
        sums = Bands()
        count = 0
        return bands
    }
}

/// Finds beats: moments when the bass jumps clear of its recent average.
struct BeatDetector {
    /// Never more than three beats a second. Beats drive visible pulses, and
    /// flashing faster than that can trigger photosensitive seizures.
    static let shortestGap: Double = 0.34

    private var average: Float = 0
    private var last: Float = 0
    private var lastTime: Double?
    private var lastBeat = -Double.infinity

    mutating func isBeat(bass: Float, at time: Double) -> Bool {
        defer { last = bass; lastTime = time }
        guard let lastTime else {
            average = bass
            return false
        }
        let previous = average
        average += (bass - average) * Float(1 - exp(-max(0, time - lastTime) / 1.0))
        guard bass > 0.01, bass > last, bass > previous * 1.25,
              time - lastBeat >= Self.shortestGap else { return false }
        lastBeat = time
        return true
    }
}

/// One band's level as motion: 0...1 against the song's own recent loudest,
/// quick to rise and slow to fall.
struct Envelope {
    private(set) var value: Float = 0
    private var loudest: Float = 0.02

    mutating func advance(toward level: Float, dt: Double) {
        loudest = max(level, 0.02, loudest * Float(exp(-dt / 10)))
        let target = min(1, level / loudest)
        let time = target > value ? 0.04 : 0.28
        value += (target - value) * Float(1 - exp(-dt / time))
    }
}

/// The music as the shader sees it, moved on once a frame.
struct MusicMotion {
    private(set) var bass = Envelope()
    private(set) var mid = Envelope()
    private(set) var treble = Envelope()
    /// 1 on a beat, fading to 0 in about half a second.
    private(set) var beat: Float = 0
    /// Runs faster the busier the music, and all but stops in silence.
    /// Accumulated, so a change of speed never makes the picture jump.
    private(set) var phase: Float = 0

    private var detector = BeatDetector()
    private var latest = Bands()
    /// Measured but not heard yet.
    private var waiting: [(due: Double, bands: Bands)] = []

    /// A new measurement. The audio is measured before it's heard, by
    /// `latency` seconds: a lot over Bluetooth.
    mutating func hear(_ bands: Bands, at time: Double, latency: Double) {
        waiting.append((time + min(max(0, latency), 2), bands))
    }

    /// Moves on to `time`. Returns whether a beat landed.
    mutating func advance(to time: Double, dt: Double, playing: Bool) -> Bool {
        var landed = false
        if playing {
            while let next = waiting.first, next.due <= time {
                latest = next.bands
                if detector.isBeat(bass: latest.bass, at: next.due) { landed = true }
                waiting.removeFirst()
            }
        } else {
            waiting.removeAll()
            latest = Bands()
        }
        bass.advance(toward: latest.bass, dt: dt)
        mid.advance(toward: latest.mid, dt: dt)
        treble.advance(toward: latest.treble, dt: dt)
        beat = landed ? 1 : beat * Float(exp(-dt / 0.18))
        phase += Float(dt) * (0.08 + 0.5 * mid.value + 0.4 * bass.value)
        return landed
    }
}
