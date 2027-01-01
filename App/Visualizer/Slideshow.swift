import Foundation

/// The looks. The raw values are saved in the settings and `shaderIndex`
/// is what Visualizer.metal switches on.
enum VisualizerEffect: String, CaseIterable, Identifiable {
    case surprise, kaleidoscope, liquid, tunnel, echoes, prism, acid, squares

    var id: String { rawValue }

    var name: String {
        switch self {
        case .surprise: "Surprise Me"
        case .kaleidoscope: "Kaleidoscope"
        case .liquid: "Liquid"
        case .tunnel: "Tunnel"
        case .echoes: "Echoes"
        case .prism: "Prism"
        case .acid: "Acid"
        case .squares: "Sliding Squares"
        }
    }

    /// The effects that draw something (all but Surprise Me).
    static let looks = allCases.filter { $0 != .surprise }

    var shaderIndex: Float { Float(Self.looks.firstIndex(of: self) ?? 0) }

    /// What the next photo gets: this effect, or for Surprise Me any look
    /// but the one showing.
    func forNextPhoto(after showing: VisualizerEffect) -> VisualizerEffect {
        self == .surprise ? Self.looks.filter { $0 != showing }.randomElement()! : self
    }
}

/// Deals 0..<count in random order, every one once before any repeats.
struct ShuffleDeck {
    let count: Int
    private var cards: [Int] = []

    init(count: Int) { self.count = count }

    mutating func deal() -> Int? {
        if cards.isEmpty { cards = Array(0..<count).shuffled() }
        return cards.popLast()
    }
}

/// Sliding Squares' moves. Each one slides the rows, or the columns, of
/// squares along. They go out one move per beat until the photo is well
/// mixed up, then the same moves are undone, which makes it whole again.
struct SquareShuffle {
    static let mostMoves = 6
    static let slideLength = 0.32
    /// How long to wait for a beat before moving anyway.
    static let beatPatience = 0.5
    /// How long the whole photo is left alone.
    static let wholeRest = 1.5

    /// Moves made so far, with a fraction while one is sliding. 0 is whole.
    private(set) var position: Double = 0
    /// Picks which moves are made; new each time the photo has been whole.
    private(set) var seed = Float(Int.random(in: 0..<100))
    private var target = 0
    private var returning = false
    private var waited = 0.0

    var isWhole: Bool { position == 0 && target == 0 }

    /// `moves` is how far to mix it up (0 leaves the photo alone). With
    /// `playing` false a slide that has begun finishes, but no more start.
    mutating func advance(by dt: Double, beat: Bool, playing: Bool, moves: Int) {
        if position != Double(target) {
            let step = dt / Self.slideLength
            position = position < Double(target) ? min(Double(target), position + step) : max(Double(target), position - step)
            guard isWhole else { return }
            returning = false
            waited = 0
            seed = Float(Int.random(in: 0..<100))
            return
        }
        guard playing else { return }
        waited += dt
        if target == 0 {
            guard moves > 0, waited >= Self.wholeRest else { return }
        }
        guard beat || waited >= (target == 0 ? Self.wholeRest : 0) + Self.beatPatience else { return }
        if target >= moves { returning = true }
        target += returning ? -1 : 1
        waited = 0
    }
}

/// Echoes' turning. Trails swirl over the whole photo, and under some of them
/// the photo turns too: it's cut into rings, a few of which are turning at
/// any moment. In each pass every ring makes a half turn, so the photo ends
/// up upside down, then upright again after the next. There's always an even
/// number of passes, done by the time the next photo is due.
struct EchoSwirl {
    private static let secondsPerPass = 5.0
    /// Time for the trails to fade into the photo once it stops.
    private static let settle = 0.5
    /// Below this strength (and so with Reduce Motion) the photo stays still.
    private static let leastStrength = 0.2

    /// 1 or -1: which way round the middle goes, picked at random. The rings
    /// outside it alternate.
    let direction: Double
    /// Picks the order the rings turn in.
    let seed = Double(Int.random(in: 0..<16))

    /// Passes made, with a fraction while one is going on. The shader works
    /// out from it how far each ring has turned.
    private(set) var position = 0.0
    /// What it was the frame before.
    private(set) var positionBefore = 0.0
    /// How far all the trails turned in the latest frame, in radians.
    private(set) var drift = 0.0
    private(set) var isFinished = false
    private var progress = 0.0
    private var elapsed = 0.0
    private var passes: Double?

    init(direction: Double = Bool.random() ? 1 : -1) { self.direction = direction }

    /// `push` is how hard the music is driving it, about 0...1: it hurries
    /// and slows the turning, but not when it ends.
    mutating func advance(by dt: Double, push: Double, hold: Double, strength: Double, playing: Bool) {
        positionBefore = position
        drift = 0
        guard playing else { return }
        let swirl = direction * dt * strength * (1.8 + 1.5 * push)
        guard strength >= Self.leastStrength || passes != nil else {
            // Just the trails turn.
            isFinished = true
            drift = swirl
            return
        }
        guard !isFinished || passes == nil else { return }
        isFinished = false
        let all = passes ?? 2 * max(1, (hold / (2 * Self.secondsPerPass)).rounded())
        passes = all
        elapsed += dt
        let left = max(0.25, hold - Self.settle - elapsed)
        progress += dt * (1 - progress) / left * (0.6 + 0.8 * push)
        if progress > 0.998 {
            progress = 1
            isFinished = true
        }
        position = all * progress
        drift = swirl * min(1, (1 - progress) * 8)
    }
}

/// When to move to the next photo: on the first beat once this one has had
/// its time, or shortly after if no beat comes.
struct SlideClock {
    enum Event { case none, fadeStarted, fadeFinished }

    static let fadeLength = 1.5
    static let beatPatience = 2.0

    /// How far the crossfade to the next photo is, 0...1.
    private(set) var fade: Double = 0
    private var fading = false
    /// Infinite before the first photo, which goes up as soon as it's ready.
    private var shown = Double.infinity
    /// Whether the first photo is up yet.
    var hasStarted: Bool { shown != .infinity }

    /// `playing` false holds the photo that's up, but finishes a fade that
    /// has begun and still lets the first photo in.
    mutating func advance(by dt: Double, hold: Double, beat: Bool, playing: Bool, nextReady: Bool) -> Event {
        if fading {
            fade = min(1, fade + dt / Self.fadeLength)
            guard fade >= 1 else { return .none }
            fading = false
            fade = 0
            shown = 0
            return .fadeFinished
        }
        if playing { shown += dt }
        let first = shown == .infinity
        let due = playing && (shown >= hold + Self.beatPatience || (shown >= hold && beat))
        guard nextReady, first || due else { return .none }
        fading = true
        return .fadeStarted
    }
}
