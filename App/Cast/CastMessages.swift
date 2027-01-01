import Foundation

/// Messages to Veyra's page on the TV (docs/cast/receiver.js), as JSON.
enum CastMessages {
    static let namespace = "urn:x-cast:au.com.sharpblue.veyra"
    /// Cast refuses messages over 64 KB, so they're sent in parts of this
    /// many bytes: small enough for the escaping each part's wrapping adds.
    static let partSize = 30_000

    static func json(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// `message` wrapped in numbered parts, which the page puts together.
    static func parts(of message: [String: Any], id: Int, size: Int = partSize) -> [String] {
        guard let text = json(message) else { return [] }
        let pieces = split(text, size: size)
        return pieces.enumerated().compactMap { i, piece in
            json(["type": "part", "id": id, "i": i, "n": pieces.count, "d": piece])
        }
    }

    /// Cuts `text` into pieces of at most `size` UTF-8 bytes, never through a
    /// character's bytes.
    static func split(_ text: String, size: Int) -> [String] {
        let bytes = Array(text.utf8)
        var pieces: [String] = []
        var start = 0
        while start < bytes.count {
            var end = min(start + size, bytes.count)
            // 10xxxxxx is the middle of a character.
            while end < bytes.count, end > start + 1, bytes[end] & 0xC0 == 0x80 { end -= 1 }
            pieces.append(String(decoding: bytes[start..<end], as: UTF8.self))
            start = end
        }
        return pieces
    }
}

/// What to change on the TV's queue so it matches the phone's.
enum CastQueueChange: Equatable {
    case none
    /// These follow what the TV already has.
    case append([Song])
    /// Everything after the playing song is replaced by these.
    case replaceRest([Song])

    /// How many songs the TV is given, so it can carry on by itself while
    /// the iPhone is locked.
    static let length = 30
    /// It's topped up once it has fewer than this.
    static let low = 15

    /// `has` and `wants` both start with the playing song.
    static func between(has: [String], wants: [Song]) -> CastQueueChange {
        let ids = wants.map(\.id)
        guard !has.isEmpty, !ids.isEmpty else { return .none }
        if ids.starts(with: has) {
            return has.count < low && ids.count > has.count ? .append(Array(wants[has.count...])) : .none
        }
        return .replaceRest(Array(wants.dropFirst()))
    }
}

extension PlayQueue {
    /// The playing song and those after it, as they'll play.
    func upcoming(_ limit: Int) -> [Song] {
        guard let current, limit > 0 else { return [] }
        if repeatMode == .one { return Array(repeating: current, count: limit) }
        var songs = Array(items[index...].prefix(limit))
        // (A cycle's end is the engine's to decide.)
        if repeatMode == .all, cycleKey == nil {
            while songs.count < limit { songs += items.prefix(limit - songs.count) }
        }
        return songs
    }

    /// How many songs on from the playing one `id` is, or nil if it isn't
    /// coming up. `moved`: the TV has changed song, so it's not this one.
    func steps(to id: String, moved: Bool) -> Int? {
        if repeatMode == .one, current?.id == id { return 0 }
        let songs = upcoming(max(CastQueueChange.length, items.count))
        return songs.indices.dropFirst(moved ? 1 : 0).first { songs[$0].id == id }
    }
}
