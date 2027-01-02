import Foundation
import SQLite3

/// The photo index that Phwoto (github.com/hobleyd/phwoto, the same team's
/// photo widget) builds on this iPhone with Apple's Vision framework: what's
/// in each photo, its place, albums and dates, searchable. iOS doesn't let
/// apps search the Photos library by what's in the pictures, so this is how
/// the slideshow finds photos to go with a song.
///
/// Veyra only reads it, over the app group the two share. It relies on
/// Phwoto's tables `photos(n, id, screenshot, …)` and the full-text `search`
/// (rowid = photos.n); if they change, this finds nothing and the photos come
/// at random, as they would without Phwoto.
struct PhwotoIndex {
    static let appGroup = "group.au.com.sharpblue.phwoto"

    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appendingPathComponent("index.sqlite")
    }

    /// Whether Phwoto has made an index here.
    static var exists: Bool {
        url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    // The same as Phwoto leaves out of a search.
    private static let filler: Set<String> = ["a", "an", "and", "at", "by", "from", "in", "my", "of", "on", "our", "the", "with"]

    /// An FTS5 query needing every word of `text`; nil if there are none.
    static func query(_ text: String) -> String? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let meaningful = words.filter { !filler.contains($0) }
        return meaningful.isEmpty ? nil : meaningful.map { "\"\($0)\"" }.joined(separator: " ")
    }

    /// Up to `count` photos (Photos library ids) matching every word of each
    /// search in turn, at random within each, leaving out `shown` and
    /// screenshots. Empty if there's no index or it can't be read.
    static func matches(_ searches: [(text: String, count: Int)], shown: Set<String>, at url: URL? = url) -> [String] {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return [] }
        var db: OpaquePointer?
        // Read and write, as the index is in WAL mode, but only ever read.
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        let sql = "SELECT id FROM photos WHERE screenshot = 0 AND n IN (SELECT rowid FROM search WHERE search MATCH ?) ORDER BY random() LIMIT ?"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var found: [String] = []
        for (text, count) in searches {
            guard let match = query(text) else { continue }
            sqlite3_reset(statement)
            sqlite3_bind_text(statement, 1, match, -1, transient)
            sqlite3_bind_int(statement, 2, Int32(count * 3 + shown.count.clamped(to: 0...300)))
            var taken = 0
            while taken < count, sqlite3_step(statement) == SQLITE_ROW {
                guard let text = sqlite3_column_text(statement, 0) else { continue }
                let id = String(cString: text)
                if shown.contains(id) || found.contains(id) { continue }
                found.append(id)
                taken += 1
            }
        }
        return found
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
