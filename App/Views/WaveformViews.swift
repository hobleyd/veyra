import Combine
import SwiftUI

/// The whole song's waveform (from its analysis), with what has played in
/// the accent colour. Drag or tap to seek.
struct WaveformScrubber: View {
    let waveform: [UInt8]
    let progress: Double
    let onSeek: (Double) -> Void

    @State private var dragging: Double?

    var body: some View {
        let shown = dragging ?? progress
        GeometryReader { geo in
            Canvas { context, size in
                Self.draw(waveform, progress: shown, in: size, context: &context)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in dragging = Self.fraction(g.location.x, width: geo.size.width) }
                    .onEnded { _ in
                        if let d = dragging { onSeek(d) }
                        dragging = nil
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(shown * 100)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSeek(min(1, progress + 0.05))
            case .decrement: onSeek(max(0, progress - 0.05))
            @unknown default: break
            }
        }
    }

    static func fraction(_ x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(1, max(0, Double(x / width)))
    }

    /// Bar heights (0...1) for a waveform of levels (0-255 = -60...0 dBFS),
    /// scaled to the song's own range: its loudest slice is full height and
    /// its quiet end (the 5th percentile, at least 9 and at most 30 dB below)
    /// near the bottom. So a heavily compressed modern master still shows its
    /// verses and choruses, and a dynamic one isn't all spikes.
    static func heights(_ waveform: [UInt8]) -> [Double] {
        let levels = waveform.map { Double($0) * 60 / 255 - 60 }
        let audible = levels.filter { $0 > -60 }.sorted()
        guard let top = audible.last else { return waveform.map { _ in 0.04 } }
        let quiet = audible[audible.count / 20]
        let range = min(30, max(9, top - quiet))
        return levels.map { min(1, max(0.04, 1 + ($0 - top) / range)) }
    }

    /// Bars, mirrored about the middle, every bin rounded.
    static func draw(_ waveform: [UInt8], progress: Double, in size: CGSize, context: inout GraphicsContext) {
        guard !waveform.isEmpty, size.width > 0 else { return }
        let scaled = heights(waveform)
        // About one bar per 3 points, each bar the peak of the bins it covers.
        let bars = max(1, min(waveform.count, Int(size.width / 3)))
        let barWidth = size.width / CGFloat(bars)
        let mid = size.height / 2
        var played = Path()
        var unplayed = Path()
        for b in 0..<bars {
            let start = b * waveform.count / bars
            let end = max(start + 1, (b + 1) * waveform.count / bars)
            let level = scaled[start..<min(end, scaled.count)].max() ?? 0
            let h = max(2, CGFloat(level) * size.height)
            let rect = CGRect(x: CGFloat(b) * barWidth + barWidth * 0.15, y: mid - h / 2,
                              width: barWidth * 0.7, height: h)
            let bar = Path(roundedRect: rect, cornerRadius: barWidth * 0.35)
            if (Double(b) + 0.5) / Double(bars) <= progress {
                played.addPath(bar)
            } else {
                unplayed.addPath(bar)
            }
        }
        context.fill(unplayed, with: .color(.secondary.opacity(0.35)))
        context.fill(played, with: .color(.accentColor))
    }
}

/// Recent output levels from the playback tap, sampled ~30 times a second.
@MainActor
final class LevelHistory: ObservableObject {
    @Published private(set) var levels: [Float]
    private var timer: AnyCancellable?
    private let state: TapState

    init(state: TapState, count: Int) {
        self.state = state
        levels = Array(repeating: 0, count: count)
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    func stop() {
        timer = nil
    }

    private func sample() {
        levels.removeFirst()
        levels.append(Self.display(state.currentRMS))
    }

    /// RMS (linear) to 0...1 on a 48 dB scale, which is how loud it looks.
    nonisolated static func display(_ rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 48) / 48))
    }
}

/// A scrolling picture of what's playing right now: works for any song,
/// including streamed ones with no analysis.
struct LiveWaveform: View {
    @StateObject private var history: LevelHistory
    var isPlaying: Bool

    init(state: TapState, isPlaying: Bool, bars: Int = 64) {
        _history = StateObject(wrappedValue: LevelHistory(state: state, count: bars))
        self.isPlaying = isPlaying
    }

    var body: some View {
        Canvas { context, size in
            let levels = history.levels
            let w = size.width / CGFloat(levels.count)
            let mid = size.height / 2
            var path = Path()
            for (i, v) in levels.enumerated() {
                let h = max(2, CGFloat(v) * size.height)
                path.addRoundedRect(in: CGRect(x: CGFloat(i) * w + w * 0.15, y: mid - h / 2, width: w * 0.7, height: h),
                                    cornerSize: CGSize(width: w * 0.35, height: w * 0.35))
            }
            context.fill(path, with: .linearGradient(
                Gradient(colors: [.accentColor.opacity(0.35), .accentColor]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        }
        .onAppear { if isPlaying { history.start() } }
        .onChange(of: isPlaying) { _, playing in playing ? history.start() : history.stop() }
        .onDisappear { history.stop() }
        .accessibilityHidden(true)
    }
}

/// A small live level meter, for the mini player.
struct LevelMeter: View {
    @StateObject private var history: LevelHistory
    var isPlaying: Bool

    init(state: TapState, isPlaying: Bool) {
        _history = StateObject(wrappedValue: LevelHistory(state: state, count: 12))
        self.isPlaying = isPlaying
    }

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            // Four bars from staggered moments, so they move independently.
            ForEach([11, 8, 5, 2], id: \.self) { i in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: 4 + CGFloat(history.levels[i]) * 14)
            }
        }
        .frame(width: 20, height: 18)
        .animation(.linear(duration: 1.0 / 30), value: history.levels)
        .onAppear { if isPlaying { history.start() } }
        .onChange(of: isPlaying) { _, playing in playing ? history.start() : history.stop() }
        .onDisappear { history.stop() }
        .accessibilityHidden(true)
    }
}
