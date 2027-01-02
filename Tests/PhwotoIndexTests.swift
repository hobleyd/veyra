import SQLite3
import XCTest
@testable import Veyra

/// Reading an index laid out as Phwoto's is (Shared/PhotoStore.swift there).
final class PhwotoIndexTests: XCTestCase {
    private var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("phwoto-\(UUID().uuidString).sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let photos: [(String, Bool, String)] = [
            ("boat-1", false, "boat water harbour"),
            ("boat-2", false, "boats lake"),
            ("shot", true, "boat screenshot"),
            ("lights", false, "harbour lights night"),
            ("dog", false, "dog grass"),
        ]
        var sql = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE photos(n INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, shuffle INTEGER NOT NULL,
                created REAL NOT NULL, keywords TEXT NOT NULL, screenshot INTEGER NOT NULL, cell TEXT, labels TEXT);
            CREATE VIRTUAL TABLE search USING fts5(text, tokenize = 'porter unicode61 remove_diacritics 2');
            """
        for (n, (id, screenshot, text)) in photos.enumerated() {
            sql += "INSERT INTO photos VALUES(\(n + 1), '\(id)', 0, 0, '', \(screenshot ? 1 : 0), NULL, NULL);"
            sql += "INSERT INTO search(rowid, text) VALUES(\(n + 1), '\(text)');"
        }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        sqlite3_close(db)
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    func testFindsPhotosOfWhatTheSongMentions() {
        // Every word of the title; then each word, plurals too, but no screenshots or repeats.
        let found = PhwotoIndex.matches([("Harbour Lights", 5), ("boat", 3), ("dog", 3)], shown: ["dog"], at: url)
        XCTAssertEqual(found.first, "lights")
        XCTAssertEqual(Set(found.dropFirst()), ["boat-1", "boat-2"])
        XCTAssertEqual(PhwotoIndex.matches([("boat", 1)], shown: [], at: url).count, 1)
    }

    func testNothingWithoutAnIndex() {
        XCTAssertEqual(PhwotoIndex.matches([("boat", 3)], shown: [], at: url.appendingPathExtension("gone")), [])
        XCTAssertNil(PhwotoIndex.query("the of a"))
        XCTAssertEqual(PhwotoIndex.query("Son of a Preacher"), "\"son\" \"preacher\"")
    }
}
