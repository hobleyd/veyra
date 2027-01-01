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

/// Echoes' turning. Trails swirl over the whole photo, surging on each beat,
/// and the photo is cut into rings that turn with them: each beat sets off
/// the next two or three. After four beats every ring has made a half turn
/// and the photo is upside down; after eight it's upright again. It goes
/// round like that until the next photo is due, always ending upright.
struct EchoSwirl {
    /// Beats to turn the whole photo upside down and back.
    static let beatsPerCycle = 8
    /// How long to wait for a beat before going on without one.
    private static let beatPatience = 1.05
    /// Time for the trails to fade into the photo once it stops.
    private static let settle = 0.5
    /// Below this strength (and so with Reduce Motion) the photo stays still.
    private static let leastStrength = 0.2

    /// 1 or -1: which way round the middle goes, picked at random. The rings
    /// outside it alternate.
    let direction: Double
    /// Picks the order the rings turn in.
    let seed = Double(Int.random(in: 0..<16))

    /// Groups of rings turned, with a fraction while one is turning. The
    /// shader works out from it how far each ring has turned.
    private(set) var position = 0.0
    /// What it was the frame before.
    private(set) var positionBefore = 0.0
    /// How far all the trails turned in the latest frame, in radians.
    private(set) var drift = 0.0
    /// Whether the photo is upright, having been round.
    private(set) var isFinished = false
    private var target = 0
    private var elapsed = 0.0
    private var waited = 0.0
    /// Seconds between the music's beats, as last heard.
    private var beatGap = 0.5
    private var sinceBeat = 0.0

    init(direction: Double = Bool.random() ? 1 : -1) { self.direction = direction }

    /// `pulse` is 1 on a beat, fading to 0 after it.
    mutating func advance(by dt: Double, beat: Bool, pulse: Double, hold: Double, strength: Double, playing: Bool) {
        positionBefore = position
        drift = 0
        // A turn that has begun finishes, even if the music stops. It takes
        // most of a beat, and hurries if the next beat is already here.
        if position < Double(target) {
            let length = min(0.8, max(0.3, beatGap * 0.85))
            position = min(Double(target), position + dt / length * max(1, Double(target) - position))
        }
        let isUpright = position == Double(target) && target % Self.beatsPerCycle == 0
        if isUpright, target > 0 { isFinished = true }
        guard playing else { return }

        elapsed += dt
        waited += dt
        sinceBeat += dt
        if beat {
            if sinceBeat < Self.beatPatience { beatGap = sinceBeat }
            sinceBeat = 0
        }
        let left = hold - Self.settle - elapsed
        if left > 0 || !isUpright { drift = direction * dt * strength * (0.6 + 3.5 * pulse) }
        guard strength >= Self.leastStrength || target % Self.beatsPerCycle != 0 else {
            // Just the trails turn.
            isFinished = true
            return
        }
        // Round again only if there's time to finish.
        let toGo = Self.beatsPerCycle - target % Self.beatsPerCycle
        if target > 0, toGo == Self.beatsPerCycle, left < Double(toGo) * beatGap * 1.1 { return }
        // Running late (few beats, or a short time per photo): don't wait.
        let patience = min(Self.beatPatience, max(0.34, left / Double(toGo)))
        guard beat || waited >= patience else { return }
        waited = 0
        target += 1
        isFinished = false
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
