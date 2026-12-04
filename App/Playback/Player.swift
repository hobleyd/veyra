import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// Plays a queue of songs from their downloaded files (or streams them when
/// they haven't been synced), levelled to the same loudness.
///
/// - The queue's rules live in `PlayQueue` (unit-tested); this class turns
///   them into sound.
/// - Where a queue comes from (`PlaySource`) decides its order: albums in
///   order; playlists, smart lists, artists and the library in shuffle cycles
///   the engine remembers; anything else shuffled once.
/// - Lock screen, Control Centre, headphones, the car and CarPlay are in
///   `Player+System.swift`.
///
/// Lives for the whole process and is set up by the AppDelegate, not by a
/// scene: CarPlay can start the app with no phone screen at all.
@MainActor
final class Player: ObservableObject {
    static let shared = Player(service: EngineMusicService.shared)

    @Published private(set) var state = PlayQueue()
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var lastError: String?
    /// The current song's loudness and waveform, once known (downloaded and
    /// measured songs only).
    @Published private(set) var analysis: SongAnalysis?
    /// Whether songs are levelled to the same loudness (Settings).
    @Published private(set) var levelling = true

    var current: Song? { state.current }
    var queue: [Song] { state.items }
    var index: Int { state.index }
    var shuffle: Bool { state.shuffle }
    var repeatMode: RepeatMode { state.repeatMode }

    let service: MusicService
    /// Levelling and metering, shared with the real-time audio tap.
    let tapState = TapState()
    let player = AVPlayer()

    var timeObserver: Any?
    var observers: [NSObjectProtocol] = []
    private var itemStatus: NSKeyValueObservation?
    private var scrobbled = false
    var artworkFor: String?
    private var lastSave = Date.distantPast
    /// Bumped by every load, so a slow one finishing late can't take over.
    private var loadToken = 0
    /// Bumped whenever a new queue starts, so an async rebuild of an older
    /// one (restoring at launch, toggling shuffle) can't replace it.
    private var queueGeneration = 0
    /// Set once levelling is changed here, so the saved setting (loaded
    /// asynchronously at launch) doesn't overwrite it.
    private var levellingChanged = false

    init(service: MusicService) {
        self.service = service
        player.automaticallyWaitsToMinimizeStalling = true
        observePlayback()
        setUpRemoteCommands()
        restore()
        Task {
            // Unless the listener changed it meanwhile: theirs is newer.
            if let on = try? await service.settings().levelling, !levellingChanged { applyLevelling(on) }
        }
    }

    // MARK: - Starting things

    /// Plays `songs` from where they came from. `startAt` is the song the
    /// listener tapped, if any: for a cycle it plays first and the rest of
    /// the cycle follows.
    func play(_ songs: [Song], startAt: Int? = nil, from source: PlaySource) {
        queueGeneration += 1
        let playable = songs.filter { $0.playbackURL != nil }
        guard !playable.isEmpty else {
            lastError = "Nothing here can be played offline yet. Sync it first."
            return
        }
        switch source {
        case .album:
            state.replace(with: songs, startAt: startAt ?? 0, isPlayable: { $0.playbackURL != nil })
            begin()
        case .once:
            state.replace(with: songs, startAt: startAt ?? 0, shuffled: true, isPlayable: { $0.playbackURL != nil })
            begin()
        case .cycle(let key):
            let start = startAt.flatMap { songs.indices.contains($0) ? songs[$0].id : nil }
            let generation = queueGeneration
            Task { await startCycle(key, pool: playable, start: start, generation: generation) }
        }
    }

    private func begin() {
        publishModes()
        load(play: true)
    }

    /// Asks the engine for the rest of the cycle and plays it.
    private func startCycle(_ key: String, pool: [Song], start: String?, generation: Int) async {
        do {
            let order = try await service.cycleOrder(collection: key, songIds: pool.map(\.id), start: start)
            guard generation == queueGeneration else { return }
            guard state.startCycle(key, pool: pool, order: songs(order.order, from: pool)) else { return }
            begin()
        } catch {
            guard generation == queueGeneration else { return }
            // The engine couldn't help: a plain shuffle is the next best thing.
            state.replace(with: pool, startAt: pool.firstIndex { $0.id == start } ?? 0, shuffled: true)
            begin()
        }
    }

    /// The songs for `ids`, from `pool`.
    private func songs(_ ids: [String], from pool: [Song]) -> [Song] {
        var byId: [String: Song] = [:]
        for song in pool where byId[song.id] == nil { byId[song.id] = song }
        return ids.compactMap { byId[$0] }
    }

    func playNext(_ song: Song) {
        guard song.playbackURL != nil else { return }
        let wasEmpty = state.isEmpty
        state.insertNext(song)
        if wasEmpty { load(play: true) } else { save() }
    }

    func addToQueue(_ songs: [Song]) {
        let playable = songs.filter { $0.playbackURL != nil }
        guard !playable.isEmpty else { return }
        let wasEmpty = state.isEmpty
        state.append(playable)
        if wasEmpty { load(play: true) } else { save() }
    }

    // MARK: - Controls

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
        save(force: true)
    }

    func resume() {
        guard current != nil else { return }
        if player.currentItem == nil {
            load(play: true, at: elapsed)
            return
        }
        activateSession()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func next() {
        if state.advance() {
            load(play: true)
        } else if let key = state.cycleKey {
            // A cycle has played out: on to the next one.
            let pool = state.pool
            let generation = queueGeneration
            Task {
                let order = try? await service.cycleOrder(collection: key, songIds: pool.map(\.id), start: nil)
                guard generation == queueGeneration else { return }
                state.continueCycle(order: songs(order?.order ?? [], from: pool))
                if state.index == 0, order?.order.isEmpty == false { load(play: true) } else { stopAtEnd() }
            }
        } else {
            stopAtEnd()
        }
    }

    private func stopAtEnd() {
        guard !state.isEmpty else { return }
        pause()
        seek(to: 0)
    }

    /// Back to the start of the song, or the previous one if it only just
    /// started.
    func previous() {
        guard !state.isEmpty else { return }
        if elapsed > 3 || !state.back() {
            seek(to: 0)
        } else {
            load(play: true)
        }
    }

    func skip(to i: Int) {
        if state.jump(to: i) { load(play: true) }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateNowPlaying() }
        }
        elapsed = seconds
    }

    /// Shuffle on/off. For a cycle collection, off plays the rest of the
    /// collection in its own order from here, and on goes back to the cycle
    /// (still skipping what has already played in it).
    func setShuffle(_ on: Bool) {
        if case .cycle(let key) = state.source, on, !state.shuffle {
            let pool = state.pool
            let start = current?.id
            let generation = queueGeneration
            Task {
                guard let order = try? await service.cycleOrder(collection: key, songIds: pool.map(\.id), start: start),
                      generation == queueGeneration
                else { return }
                state.startCycle(key, pool: pool, order: songs(order.order, from: pool))
                publishModes()
                save()
            }
            return
        }
        state.setShuffle(on)
        publishModes()
        save()
    }

    func cycleRepeat() {
        setRepeat(repeatMode == .off ? .all : repeatMode == .all ? .one : .off)
    }

    func setRepeat(_ mode: RepeatMode) {
        state.repeatMode = mode
        publishModes()
        save()
    }

    func removeFromQueue(at offsets: IndexSet) {
        switch state.remove(at: offsets) {
        case .emptied:
            stop()
            return
        case .reachedEnd:
            load(play: false)
            pause()
        case .currentReplaced:
            load(play: isPlaying)
        case .currentKept:
            break
        }
        save()
    }

    func moveInQueue(from: IndexSet, to: Int) {
        state.move(from: from, to: to)
        save()
    }

    func stop() {
        loadToken += 1
        queueGeneration += 1
        player.replaceCurrentItem(with: nil)
        state.clear()
        isPlaying = false
        elapsed = 0
        duration = 0
        analysis = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        save(force: true)
    }

    // MARK: - Levelling

    func setLevelling(_ on: Bool) {
        levellingChanged = true
        applyLevelling(on)
        Task { try? await service.setLevelling(on) }
    }

    private func applyLevelling(_ on: Bool) {
        levelling = on
        tapState.enabled.store(on ? 1 : 0, ordering: .relaxed)
        tapState.set(gainDB: analysis?.gainDb ?? 0)
    }

    // MARK: - Loading

    func load(play: Bool, at seconds: Double = 0) {
        guard let song = current else { return }
        guard let url = song.playbackURL else {
            // Offline and not downloaded: move on rather than stop dead.
            if state.advance() {
                load(play: play)
            } else {
                lastError = "“\(song.title)” isn't downloaded."
            }
            return
        }
        loadToken += 1
        let token = loadToken
        lastError = nil
        scrobbled = false
        analysis = nil
        elapsed = seconds
        duration = Double(song.duration ?? 0)
        isPlaying = play
        // Stop the last song now, rather than let it run on (at the new
        // song's gain) while this one gets ready.
        player.pause()
        if play, let key = state.cycleKey {
            Task { try? await service.cyclePlayed(collection: key, songId: song.id) }
        }

        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        itemStatus = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.player.currentItem === item else { return }
                if item.status == .failed {
                    self.lastError = item.error?.localizedDescription ?? "The song couldn't be played."
                }
                let d = item.duration.seconds
                if d.isFinite, d > 0 { self.duration = d; self.updateNowPlaying() }
            }
        }
        Task {
            // The gain has to be set before the first sample plays, or the
            // song would jump in level a moment after it starts.
            let measured = try? await service.songAnalysis(id: song.id)
            guard token == loadToken else { return }
            analysis = measured ?? nil
            tapState.set(gainDB: analysis?.gainDb ?? 0)
            await AudioTap.attach(to: item, state: tapState)
            guard token == loadToken else { return }
            player.replaceCurrentItem(with: item)
            if seconds > 0 {
                await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
            }
            guard token == loadToken else { return }
            if play {
                activateSession()
                player.play()
            }
            updateNowPlaying()
        }
        updateNowPlaying()
        save(force: true)
    }

    func finishedSong() {
        if repeatMode == .one {
            seek(to: 0)
            player.play()
            return
        }
        scrobbleIfDue(force: true)
        next()
    }

    func tick(_ time: CMTime) {
        let t = time.seconds
        guard t.isFinite else { return }
        elapsed = t
        #if DEBUG
        if Int(t * 2) % 10 == 0 {
            let db = { (x: Float) in x > 0 ? String(format: "%.1f", 20 * log10(x)) : "-inf" }
            print("[veyra] playing \(current?.suffix ?? "?") \(current?.title ?? "") at \(Int(t))s of \(Int(duration))s, file: \(current?.isDownloaded == true) gain \(analysis.map { String(format: "%+.1f", $0.gainDb) } ?? "none") dB rms \(db(tapState.currentRMS)) dB peak \(db(tapState.currentPeak)) dB limiter \(db(tapState.currentReduction)) dB cycle \(state.cycleKey ?? "-")")
        }
        #endif
        scrobbleIfDue(force: false)
        if Date().timeIntervalSince(lastSave) > 15 { save() }
    }

    /// Counts a play once half the song, or four minutes, has been heard.
    private func scrobbleIfDue(force: Bool) {
        guard !scrobbled, let song = current else { return }
        let length = duration > 0 ? duration : Double(song.duration ?? 0)
        guard force || (length > 30 && (elapsed >= length / 2 || elapsed >= 240)) else { return }
        scrobbled = true
        let time = Int(Date().timeIntervalSince1970 * 1000)
        let service = self.service
        Task.detached { _ = try? await service.scrobble(songId: song.id, timeMs: time) }
    }

    func setError(_ message: String?) {
        lastError = message
    }

    // MARK: - Remembering the queue

    private struct Saved: Codable {
        var queue: PlayQueue
        var elapsed: Double
    }

    private var saveURL: URL { Engine.shared.dataDir.appendingPathComponent("queue.json") }
    private let saveQueue = DispatchQueue(label: "veyra.queue-save", qos: .utility)

    func save(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastSave) > 2 else { return }
        lastSave = Date()
        let saved = Saved(queue: state, elapsed: elapsed)
        let url = saveURL
        // Off the main thread: "Shuffle Everything" can queue thousands of songs.
        saveQueue.async {
            if let data = try? JSONEncoder().encode(saved) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Puts back the queue from last time, paused, so "play" in the car
    /// carries on where it left off. A cycle is rebuilt from the engine,
    /// which knows what played after the queue was last saved.
    private func restore() {
        guard let data = try? Data(contentsOf: saveURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.queue.isValid, !saved.queue.isEmpty else { return }
        state = saved.queue
        elapsed = saved.elapsed
        duration = Double(current?.duration ?? 0)
        publishModes()
        updateNowPlaying()
        if let key = state.cycleKey {
            let pool = state.pool
            let start = current?.id
            let generation = queueGeneration
            Task {
                guard let order = try? await service.cycleOrder(collection: key, songIds: pool.map(\.id), start: start),
                      generation == queueGeneration
                else { return }
                let resumeAt = elapsed
                state.startCycle(key, pool: pool, order: songs(order.order, from: pool))
                elapsed = resumeAt
                updateNowPlaying()
            }
        }
    }
}
