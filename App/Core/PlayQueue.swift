import Foundation

enum RepeatMode: String, Codable {
    case off, all, one
}

/// The play queue's rules, with nothing about audio: which song is current,
/// what next/previous do, shuffle and repeat, editing the queue. `Player`
/// owns one and drives AVPlayer from it. Kept as a plain value so it can be
/// unit-tested and saved as it is.
///
/// Songs are tracked by position, never by value, because a playlist can
/// hold the same song twice.
struct PlayQueue: Codable, Equatable {
    /// In playing order (shuffled when `shuffle` is on).
    private(set) var items: [Song] = []
    /// In the order they were queued, for turning shuffle off again.
    private(set) var original: [Song] = []
    private(set) var index = 0
    private(set) var shuffle = false
    var repeatMode: RepeatMode = .off

    var current: Song? { items.indices.contains(index) ? items[index] : nil }
    var isEmpty: Bool { items.isEmpty }

    /// Replaces the queue with the playable songs of `songs`, starting at
    /// `startAt` (or the nearest playable song before it). Returns false,
    /// changing nothing, if none can be played.
    @discardableResult
    mutating func replace<R: RandomNumberGenerator>(
        with songs: [Song], startAt: Int = 0, shuffled: Bool = false,
        isPlayable: (Song) -> Bool = { _ in true }, using rng: inout R
    ) -> Bool {
        var playable: [Song] = []
        var startPos = 0
        for (i, song) in songs.enumerated() where isPlayable(song) {
            if i <= startAt { startPos = playable.count }
            playable.append(song)
        }
        guard !playable.isEmpty else { return false }
        original = playable
        shuffle = shuffled
        if shuffled {
            if startAt > 0 {
                var rest = playable
                let first = rest.remove(at: startPos)
                items = [first] + rest.shuffled(using: &rng)
            } else {
                items = playable.shuffled(using: &rng)
            }
            index = 0
        } else {
            items = playable
            index = startPos
        }
        return true
    }

    @discardableResult
    mutating func replace(with songs: [Song], startAt: Int = 0, shuffled: Bool = false,
                          isPlayable: (Song) -> Bool = { _ in true }) -> Bool {
        var rng = SystemRandomNumberGenerator()
        return replace(with: songs, startAt: startAt, shuffled: shuffled, isPlayable: isPlayable, using: &rng)
    }

    /// Moves to the next song. Returns false at the end of the queue (unless
    /// repeating all), leaving the last song current.
    mutating func advance() -> Bool {
        guard !items.isEmpty else { return false }
        if index + 1 < items.count {
            index += 1
            return true
        }
        if repeatMode == .all {
            index = 0
            return true
        }
        return false
    }

    /// Moves to the previous song. Returns false at the start.
    mutating func back() -> Bool {
        guard index > 0 else { return false }
        index -= 1
        return true
    }

    mutating func jump(to i: Int) -> Bool {
        guard items.indices.contains(i) else { return false }
        index = i
        return true
    }

    mutating func setShuffle<R: RandomNumberGenerator>(_ on: Bool, using rng: inout R) {
        guard on != shuffle else { return }
        shuffle = on
        guard let now = current else { return }
        if on {
            var rest = items
            rest.remove(at: index)
            items = [now] + rest.shuffled(using: &rng)
            index = 0
        } else {
            // The current song's place in the original order: the nth copy of
            // it here is the nth copy there.
            let copy = items[..<index].filter { $0 == now }.count
            let positions = original.indices.filter { original[$0] == now }
            items = original
            index = positions.indices.contains(copy) ? positions[copy] : (positions.first ?? 0)
        }
    }

    mutating func setShuffle(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(on, using: &rng)
    }

    /// Puts a song straight after the current one.
    mutating func insertNext(_ song: Song) {
        if items.isEmpty {
            replace(with: [song])
            return
        }
        items.insert(song, at: index + 1)
        if shuffle { original.append(song) } else { original = items }
    }

    mutating func append(_ songs: [Song]) {
        if items.isEmpty {
            replace(with: songs)
            return
        }
        items.append(contentsOf: songs)
        original.append(contentsOf: songs)
    }

    enum Removal: Equatable {
        /// The current song is still playing.
        case currentKept
        /// The current song was removed; the one now current should start.
        case currentReplaced
        /// The current song was removed and was the last: stop at the end.
        case reachedEnd
        /// Nothing is left.
        case emptied
    }

    mutating func remove(at offsets: IndexSet) -> Removal {
        let valid = IndexSet(offsets.filter { items.indices.contains($0) })
        guard !valid.isEmpty else { return .currentKept }
        let removingCurrent = valid.contains(index)
        let before = valid.filter { $0 < index }.count
        let removed = valid.map { items[$0] }
        items.remove(atOffsets: valid)
        if shuffle {
            for song in removed {
                if let i = original.firstIndex(of: song) { original.remove(at: i) }
            }
        } else {
            original = items
        }
        if items.isEmpty {
            clear()
            return .emptied
        }
        let newIndex = index - before
        if removingCurrent && newIndex >= items.count {
            index = items.count - 1
            return .reachedEnd
        }
        index = max(0, min(newIndex, items.count - 1))
        return removingCurrent ? .currentReplaced : .currentKept
    }

    mutating func move(from: IndexSet, to: Int) {
        guard !items.isEmpty else { return }
        var positions = Array(items.indices)
        positions.move(fromOffsets: from, toOffset: to)
        items.move(fromOffsets: from, toOffset: to)
        index = positions.firstIndex(of: index) ?? 0
        if !shuffle { original = items }
    }

    mutating func clear() {
        items = []
        original = []
        index = 0
    }

    /// Repairs a queue loaded from disk.
    var isValid: Bool { items.isEmpty ? index == 0 : items.indices.contains(index) }
}
