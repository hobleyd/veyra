import Foundation

/// The looks. The raw values are saved in the settings and `shaderIndex`
/// is what Visualizer.metal switches on.
enum VisualizerEffect: String, CaseIterable, Identifiable {
    case surprise, pulse, kaleidoscope, liquid, tunnel, echoes, prism, acid

    var id: String { rawValue }

    var name: String {
        switch self {
        case .surprise: "Surprise Me"
        case .pulse: "Pulse"
        case .kaleidoscope: "Kaleidoscope"
        case .liquid: "Liquid"
        case .tunnel: "Tunnel"
        case .echoes: "Echoes"
        case .prism: "Prism"
        case .acid: "Acid"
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
