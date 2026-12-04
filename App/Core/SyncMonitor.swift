import Foundation
import Network
import UIKit

extension Notification.Name {
    /// Posted when what's on the phone changes (a sync finished, something
    /// was added or removed), so lists and CarPlay reload.
    static let veyraLibraryChanged = Notification.Name("veyraLibraryChanged")
}

/// Starts syncs, follows their progress, and tells everything else when the
/// library has changed.
///
/// v1 limit: the download runs on a Rust thread, which iOS suspends shortly
/// after the app leaves the screen. A background task buys it some minutes;
/// after that it stops and carries on the next time the app is opened (each
/// song is recorded only when complete, so nothing is lost).
@MainActor
final class SyncMonitor: ObservableObject {
    static let shared = SyncMonitor()

    @Published private(set) var status = SyncStatus()
    /// Bumped whenever the library changes; views reload on it.
    @Published private(set) var revision = 0
    @Published var lastError: String?

    private var polling = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let pathMonitor = NWPathMonitor()
    private var path: NWPath?
    private var autoStartPending = false

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                self.path = path
                if self.autoStartPending {
                    self.autoStartPending = false
                    self.autoStart()
                }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    var autoSync: Bool {
        get { UserDefaults.standard.object(forKey: "sync.auto") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sync.auto"); objectWillChange.send() }
    }

    /// Automatic syncs wait for Wi-Fi (or any network that isn't mobile data
    /// or a personal hotspot). Tapping Sync Now always syncs.
    var wifiOnly: Bool {
        get { UserDefaults.standard.object(forKey: "sync.wifiOnly") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sync.wifiOnly"); objectWillChange.send() }
    }

    /// The sync Veyra does by itself when it opens, if the settings allow.
    func autoStart() {
        guard autoSync, ServerSettings.load().isComplete else { return }
        guard let path else {
            // The first network report hasn't arrived yet.
            autoStartPending = true
            return
        }
        guard path.status == .satisfied else { return }
        if wifiOnly, path.isExpensive || path.isConstrained { return }
        start()
    }

    func start() {
        Task {
            do {
                try await Engine.shared.run("sync_start")
                lastError = nil
                beginBackgroundTask()
                poll()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func cancel() {
        Task { try? await Engine.shared.run("sync_cancel") }
    }

    /// Adds something to sync and starts syncing it.
    func add(kind: String, ref: String, name: String, subtitle: String? = nil, coverArt: String? = nil) async throws -> Int {
        var args: [String: Any] = ["kind": kind, "ref": ref, "name": name]
        if let subtitle { args["subtitle"] = subtitle }
        if let coverArt { args["coverArt"] = coverArt }
        let id = try await Engine.shared.call("sync_add", args, as: Int.self)
        changed()
        start()
        return id
    }

    /// Stops syncing something and deletes its songs (unless something else
    /// that syncs still wants them).
    func remove(itemId: Int) async throws {
        try await Engine.shared.run("sync_remove", ["id": itemId])
        changed()
    }

    func changed() {
        revision += 1
        NotificationCenter.default.post(name: .veyraLibraryChanged, object: nil)
    }

    /// Picks up a sync that's already running (e.g. after coming back to the
    /// foreground).
    func refresh() {
        Task {
            if let s = try? await Engine.shared.call("sync_status", as: SyncStatus.self) {
                status = s
                if s.running { poll() }
            }
        }
    }

    private func poll() {
        guard !polling else { return }
        polling = true
        Task {
            var lastDone = -1
            while true {
                guard let s = try? await Engine.shared.call("sync_status", as: SyncStatus.self) else { break }
                status = s
                // Let lists show songs as they arrive, not only at the end.
                if s.phase == "downloading", s.done != lastDone, s.done % 10 == 0 {
                    lastDone = s.done
                    changed()
                }
                if !s.running { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            polling = false
            changed()
            endBackgroundTask()
        }
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Veyra sync") { [weak self] in
            // Out of time: stop cleanly so the song in flight isn't left half
            // written, and let the next launch carry on.
            MainActor.assumeIsolated {
                self?.cancel()
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
