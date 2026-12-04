import Foundation

// The screens' logic, kept out of the views so it can be tested against a
// fake MusicService. Views own these with @StateObject and only display and
// forward taps.

/// Settings: the server account, download quality and levelling.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var server: ServerSettings
    @Published private(set) var saved: ServerSettings
    @Published private(set) var testing = false
    @Published private(set) var result: (ok: Bool, message: String)?
    @Published var maxBitrate = 0
    @Published var levelling = true

    static let bitrates = [0, 320, 256, 192, 128]

    private let service: MusicService
    private let store: (ServerSettings) -> Void
    private let configure: (ServerSettings) -> Void

    init(service: MusicService = EngineMusicService.shared,
         initial: ServerSettings = .load(),
         store: @escaping (ServerSettings) -> Void = { $0.save() },
         configure: @escaping (ServerSettings) -> Void = { Engine.shared.configure(from: $0) }) {
        self.service = service
        self.server = initial
        self.saved = initial
        self.store = store
        self.configure = configure
    }

    var hasChanges: Bool { server != saved }
    var canTest: Bool { server.isComplete && !testing }

    func load() async {
        if let s = try? await service.settings() {
            maxBitrate = s.maxBitrate
            levelling = s.levelling
        }
    }

    /// Tidies the address, saves the account and checks it against the server.
    func saveAndTest() async {
        testing = true
        defer { testing = false }
        server.url = Self.normalised(server.url)
        server.username = server.username.trimmingCharacters(in: .whitespacesAndNewlines)
        store(server)
        saved = server
        configure(server)
        do {
            let ping = try await service.ping()
            result = (true, "Connected (Subsonic API \(ping.version))")
        } catch {
            result = (false, error.localizedDescription)
        }
    }

    func setMaxBitrate(_ kbps: Int) async {
        maxBitrate = kbps
        try? await service.setMaxBitrate(kbps)
    }

    /// "airsonic.example.com/" → "https://airsonic.example.com"
    static func normalised(_ url: String) -> String {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty, !u.contains("://") { u = "https://" + u }
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }
}

/// The Sync screen: what syncs and how much is on the phone.
@MainActor
final class SyncScreenModel: ObservableObject {
    @Published private(set) var items: [SyncItem] = []
    @Published private(set) var storage: Storage?
    /// Songs whose files are damaged (on the server as well as here).
    @Published private(set) var damaged: [DamagedSong] = []

    private let service: MusicService

    init(service: MusicService = EngineMusicService.shared) {
        self.service = service
    }

    func reload() async {
        if let items = try? await service.syncItems(kind: nil) { self.items = items }
        storage = try? await service.storage()
        damaged = (try? await service.damagedSongs()) ?? []
    }

    func removeAll() async {
        try? await service.removeAllDownloads()
        await reload()
    }

    /// "Stops at about 55%" / "Won't play".
    static func damage(_ d: DamagedSong) -> String {
        d.decoded <= 0 ? "Won't play at all" : "Only the first \(Int(d.decoded * 100))% plays"
    }

    /// "Album · 12 of 20 · 310 MB", or the problem if the last sync had one.
    static func detail(_ item: SyncItem) -> String {
        if let e = item.error { return "\(item.kindTitle) · \(e)" }
        if item.songCount == 0 { return "\(item.kindTitle) · waiting for the next sync" }
        var parts = [item.kindTitle]
        parts.append(item.downloaded == item.songCount ? "\(item.songCount) songs" : "\(item.downloaded) of \(item.songCount)")
        if item.bytes > 0 { parts.append(Format.bytes(item.bytes)) }
        return parts.joined(separator: " · ")
    }
}

/// Pages through one of the server's album lists.
@MainActor
final class AlbumPagerModel: ObservableObject {
    @Published private(set) var albums: [Album] = []
    @Published private(set) var done = false
    @Published private(set) var error: String?

    let type: AlbumListType
    let genre: String?
    static let pageSize = 60
    /// "Random" never runs out; stop after this many.
    static let randomLimit = 120

    private let service: MusicService
    private var loading = false

    init(type: AlbumListType, genre: String? = nil, service: MusicService = EngineMusicService.shared) {
        self.type = type
        self.genre = genre
        self.service = service
    }

    func reload() async {
        albums = []
        done = false
        error = nil
        await more()
    }

    func more() async {
        guard !loading, !done else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await service.albumList(type, genre: genre, offset: albums.count, size: Self.pageSize)
            let seen = Set(albums.map(\.id))
            albums += page.filter { !seen.contains($0.id) }
            done = page.count < Self.pageSize || (type == .random && albums.count >= Self.randomLimit)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Updates the "synced" badges in place (reloading would lose the pages
    /// already scrolled through).
    func refreshSynced() async {
        guard let items = try? await service.syncItems(kind: "album") else { return }
        let byRef = Dictionary(items.map { ($0.ref, $0.id) }, uniquingKeysWith: { a, _ in a })
        for i in albums.indices {
            albums[i].synced = byRef[albums[i].id]
        }
    }
}

/// Searching the server as the listener types.
@MainActor
final class SearchModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var results: SearchResults?
    @Published private(set) var error: String?

    private let service: MusicService
    private let debounce: Duration

    init(service: MusicService = EngineMusicService.shared, debounce: Duration = .milliseconds(350)) {
        self.service = service
        self.debounce = debounce
    }

    var isEmpty: Bool {
        guard let r = results else { return false }
        return r.artists.isEmpty && r.albums.isEmpty && r.songs.isEmpty
    }

    /// Runs when the query changes; a newer query cancels this one.
    func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            results = nil
            error = nil
            return
        }
        try? await Task.sleep(for: debounce)
        guard !Task.isCancelled, q == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        do {
            let r = try await service.search(q)
            guard !Task.isCancelled else { return }
            results = r
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Making or changing a smart list.
@MainActor
final class SmartListEditorModel: ObservableObject {
    @Published var name: String
    @Published var rule: SmartRule
    @Published var useYears: Bool
    @Published var fromYear: Int
    @Published var toYear: Int
    @Published var syncNow = true
    @Published private(set) var genres: [Genre] = []
    @Published private(set) var preview: SmartPreview?
    @Published private(set) var previewing = false
    @Published var error: String?

    let listId: Int?
    private let service: MusicService

    init(listId: Int? = nil, name: String = "", rule: SmartRule = SmartRule(),
         service: MusicService = EngineMusicService.shared) {
        self.listId = listId
        self.name = name
        self.rule = rule
        self.service = service
        useYears = rule.fromYear != nil || rule.toYear != nil
        fromYear = rule.fromYear ?? 1980
        toYear = rule.toYear ?? 1989
    }

    var isNew: Bool { listId == nil }
    var selectedGenres: Set<String> { Set(rule.genres ?? []) }

    /// The rule as it will be saved.
    var finalRule: SmartRule {
        var r = rule
        r.fromYear = useYears ? min(fromYear, toYear) : nil
        r.toYear = useYears ? max(fromYear, toYear) : nil
        if r.genres?.isEmpty == true { r.genres = nil }
        return r
    }

    /// A rule needs something to draw from.
    var isValid: Bool {
        let r = finalRule
        return r.list != nil || r.fromYear != nil || !(r.genres ?? []).isEmpty
    }

    var canSave: Bool { isValid && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    func loadGenres() async {
        genres = (try? await service.genres()) ?? []
    }

    func toggle(genre: String) {
        var set = selectedGenres
        if set.contains(genre) { set.remove(genre) } else { set.insert(genre) }
        // Keep the server's order.
        let ordered = genres.map(\.value).filter(set.contains) + set.subtracting(genres.map(\.value)).sorted()
        rule.genres = ordered.isEmpty ? nil : ordered
    }

    func setDecade(_ start: Int) {
        useYears = true
        fromYear = start
        toYear = start + 9
    }

    func runPreview() async {
        previewing = true
        defer { previewing = false }
        do {
            preview = try await service.smartPreview(finalRule)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Saves it; returns the new list's id (to sync it) or nil on failure.
    func save() async -> Int? {
        do {
            let id = try await service.saveSmartList(id: listId, name: name.trimmingCharacters(in: .whitespaces), rule: finalRule)
            return id
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func delete() async -> Bool {
        guard let listId else { return false }
        do {
            try await service.deleteSmartList(id: listId)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
