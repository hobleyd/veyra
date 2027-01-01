import Foundation

// When lyrics show. Plain values with no Apple frameworks, so the rules are
// unit-tested.

/// A line and when it's sung, in seconds. Empty text is a gap in the singing.
struct LyricLine: Codable, Equatable {
    var time: Double
    var text: String
}

/// What the engine has for a song.
struct SongLyrics: Codable, Equatable {
    enum Source: String, Codable {
        case file, lrclib, generated, instrumental
        /// Nothing found: they could be generated.
        case none
    }

    var source: Source
    var lines: [LyricLine]
}

/// A word (or a few) as speech recognition heard it.
struct HeardWord: Equatable {
    var text: String
    var start: Double
    var end: Double
    /// 0...1.
    var confidence: Double
}

enum LyricTiming {
    /// A line with nothing after it goes away after this long.
    static let longestShown = 10.0
    /// Words the recogniser is less sure of than this are left out.
    static let leastConfidence = 0.4
    private static let breath = 0.8
    private static let longestLine = 38

    /// The line to show at `time`, if any. `lines` are in time order.
    static func line(at time: Double, in lines: [LyricLine]) -> LyricLine? {
        guard let line = lines.last(where: { $0.time <= time }), !line.text.isEmpty,
              time - line.time <= longestShown else { return nil }
        return line
    }

    /// Puts recognised words into lines: a new one where the singer takes a
    /// breath, or when one gets too long for the screen.
    static func lines(from words: [HeardWord]) -> [LyricLine] {
        var lines: [LyricLine] = []
        var lastEnd = 0.0
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.confidence >= leastConfidence else { continue }
            let gap = word.start - lastEnd
            if var line = lines.last, gap < breath, line.text.count + text.count < longestLine {
                line.text += " " + text
                lines[lines.count - 1] = line
            } else {
                // Clear the screen for a break, rather than leave a line up.
                if !lines.isEmpty, gap > 3 { lines.append(LyricLine(time: lastEnd + 1, text: "")) }
                lines.append(LyricLine(time: word.start, text: text))
            }
            lastEnd = max(lastEnd, word.end)
        }
        if !lines.isEmpty { lines.append(LyricLine(time: lastEnd + 1, text: "")) }
        return lines
    }
}
