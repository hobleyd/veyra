import BackgroundTasks
import Foundation
import Network
import os
import UIKit

extension Notification.Name {
    /// Posted when what's on the phone changes (a sync finished, something
    /// was added or removed), so lists and CarPlay reload.
    static let veyraLibraryChanged = Notification.Name("veyraLibraryChanged")
}

/// Starts syncs, follows their progress, and tells everything else when the
/// library has changed.
///
/// The download runs on a Rust thread, which iOS suspends shortly after the
/// app leaves the screen unless something keeps the app running. A sync the
/// user starts runs as a continued processing task: iOS keeps the app going
/// in the background and with the phone locked, and shows the sync's progress
/// itself (Dynamic Island, Lock Screen), where it can also be stopped. The
/// sync Veyra starts by itself at launch isn't user initiated, so it gets
/// only an ordinary background task: some seconds, then it stops and carries
/// on next time (each song is recorded only when complete, so nothing is
/// lost). So does a user sync when iOS won't run a continued task right now.
@MainActor
final class SyncMonitor: ObservableObject {
    static let shared = SyncMonitor(service: EngineMusicService.shared)

    let service: MusicService

    @Published private(set) var status = SyncStatus()
    /// Bumped whenever the library changes; views reload on it.
    @Published private(set) var revision = 0
    /// Each sync item's counts, refreshed while a sync runs, so a Sync button
    /// can show how far its own item has got.
    @Published private(set) var items: [Int: SyncItem] = [:]
    @Published var lastError: String?

    private var polling = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let pathMonitor = NWPathMonitor()
    private var path: NWPath?
    private var autoStartPending = false

    private static let log = Logger(subsystem: "au.com.sharpblue.veyra", category: "sync")
    /// Set once a continued processing task has been submitted for the sync
    /// that's running; the task itself arrives shortly after.
    private var continuedRequested = false
    private var continuedTask: BGContinuedProcessingTask?
    /// The progress shown to iOS only goes up, though each phase of a sync
    /// counts from zero.
    private var continuedFloor = 0.0
    private var seenDownloading = false

    init(service: MusicService) {
        self.service = service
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

    /// Whether the network is mobile data (or a hotspot, or in Low Data
    /// Mode), or not known yet.
    var onMobileData: Bool { path.map { $0.isExpensive || $0.isConstrained } ?? true }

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
        start(userInitiated: false)
    }

    /// Starts a sync. `userInitiated` is for a sync the user asked for (Sync
    /// Now, a Sync button), which may keep running in the background.
    func start(userInitiated: Bool = true) {
        Task { await startNow(userInitiated: userInitiated) }
    }

    private func startNow(userInitiated: Bool) async {
        do {
            try await service.startSync()
            lastError = nil
            // Show it as running straight away rather than after the first
            // poll; the poll corrects it within half a second.
            if !status.running { status = SyncStatus(running: true, phase: "checking") }
            // Not both: the ordinary background task cancels the sync when its
            // few seconds run out, which would cut the continued task short.
            if !(userInitiated && requestContinuedTask()) { beginBackgroundTask() }
            poll()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func cancel() {
        Task { try? await service.cancelSync() }
    }

    /// Adds something to sync and starts syncing it.
    func add(kind: String, ref: String, name: String, subtitle: String? = nil, coverArt: String? = nil) async throws -> Int {
        let id = try await service.addSyncItem(kind: kind, ref: ref, name: name, subtitle: subtitle, coverArt: coverArt)
        changed()
        // Awaited, so the caller's button goes from busy straight to progress.
        await startNow(userInitiated: true)
        return id
    }

    /// Stops syncing something and deletes its songs (unless something else
    /// that syncs still wants them).
    func remove(itemId: Int) async throws {
        try await service.removeSyncItem(id: itemId)
        changed()
    }

    func changed() {
        revision += 1
        NotificationCenter.default.post(name: .veyraLibraryChanged, object: nil)
    }

    /// How far a sync item has got in the sync that's running, or nil when it
    /// isn't waiting on one (no sync running, or everything it wants is here).
    func progress(itemId: Int) -> ItemProgress? {
        guard status.running else { return nil }
        // Not refreshed yet, or not yet looked up on the server: its song
        // count isn't known.
        guard let item = items[itemId], item.syncedAt != nil, item.songCount > 0 else { return .counting }
        guard item.downloaded < item.songCount else { return nil }
        return .downloading(Double(item.downloaded) / Double(item.songCount))
    }

    private func refreshItems() async {
        guard let list = try? await service.syncItems(kind: nil) else { return }
        items = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Picks up a sync that's already running (e.g. after coming back to the
    /// foreground).
    func refresh() {
        Task {
            if let s = try? await service.syncStatus() {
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
            var tick = 0
            while true {
                guard let s = try? await service.syncStatus() else { break }
                status = s
                updateContinuedTask()
                if tick % 2 == 0 { await refreshItems() }
                tick += 1
                // Let lists show songs as they arrive, not only at the end.
                if s.phase == "downloading", s.done != lastDone, s.done % 10 == 0 {
                    lastDone = s.done
                    changed()
                }
                if !s.running { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            await refreshItems()
            polling = false
            changed()
            endBackgroundTask()
            finishContinuedTask(success: !status.running && status.errors.isEmpty)
        }
    }

    // MARK: Continued processing

    /// Asks iOS to keep the sync running in the background. False when it
    /// won't (not permitted, or not right now), so the caller falls back.
    private func requestContinuedTask() -> Bool {
        if continuedRequested { return true }  // the running sync already has one
        let bundle = Bundle.main.bundleIdentifier ?? "au.com.sharpblue.veyra"
        let identifier = "\(bundle).sync.\(UUID().uuidString)"
        // Continued processing tasks may be registered at any time, and each
        // identifier is new, so this never registers one twice. On the main
        // queue, so the handler can touch this object directly.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.attach(task)
            }
        }
        guard registered else {
            Self.log.error("Couldn't register \(identifier, privacy: .public): not in BGTaskSchedulerPermittedIdentifiers")
            return false
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Syncing music", subtitle: "Checking the server")
        // Run now or not at all: a queued request could start after the sync
        // has finished.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.log.error("Continued processing task refused: \(error.localizedDescription, privacy: .public)")
            return false
        }
        continuedRequested = true
        continuedFloor = 0
        seenDownloading = false
        return true
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        // The sync finished (or a newer one took over) before iOS started it.
        guard continuedRequested, continuedTask == nil, status.running || polling else {
            task.setTaskCompleted(success: true)
            return
        }
        continuedTask = task
        task.progress.totalUnitCount = 1000
        // Stopped from the system UI, or iOS needs the resources back: stop
        // cleanly, and the next sync carries on from here.
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.cancel()
                    self?.finishContinuedTask(success: false)
                }
            }
        }
        updateContinuedTask()
    }

    private func updateContinuedTask() {
        guard let task = continuedTask else { return }
        let s = status
        // A rough share of the whole sync for each phase. Measuring loudness
        // runs before downloading (songs left from a stopped sync) and after.
        let overall: Double
        switch s.phase {
        case "checking": overall = 0.05 * s.fraction
        case "downloading":
            seenDownloading = true
            overall = 0.10 + 0.75 * s.fraction
        case "covers": overall = 0.85 + 0.05 * s.fraction
        case "analyzing": overall = seenDownloading ? 0.90 + 0.09 * s.fraction : 0.05 + 0.05 * s.fraction
        case "cleaning": overall = seenDownloading ? 0.99 : 0.05
        default: overall = continuedFloor
        }
        continuedFloor = max(continuedFloor, min(1, overall))
        task.progress.completedUnitCount = Int64(continuedFloor * 1000)
        task.updateTitle("Syncing music", subtitle: s.running ? s.phaseTitle : (s.result ?? "Done"))
    }

    private func finishContinuedTask(success: Bool) {
        continuedRequested = false
        guard let task = continuedTask else { return }
        continuedTask = nil
        if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
        task.setTaskCompleted(success: success)
    }

    // MARK: Ordinary background task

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

enum ItemProgress: Equatable {
    /// Working out which songs it has.
    case counting
    /// Downloading; the fraction of its songs on the phone.
    case downloading(Double)
}
