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

    @Published private(set) var state = PlayQueue() {
        didSet {
            queueChanged = true
            remote?.queueChanged()
        }
    }
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var lastError: String?
    /// The current song's loudness and waveform, once known (downloaded and
    /// measured songs only).
    @Published private(set) var analysis: SongAnalysis?
    /// Whether songs are levelled to the same loudness (Settings).
    @Published private(set) var levelling = true

    /// The Chromecast that's playing instead of this phone, if one is.
    @Published private(set) var remote: RemotePlayer?

    /// Where the song is right now (`elapsed` is only published twice a second).
    var time: Double { remote?.time ?? player.currentTime().seconds }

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
    /// Whether the queue (not just the position in it) needs writing out.
    private var queueChanged = false
    /// Bumped by every load, so a slow one finishing late can't take over.
    private var loadToken = 0
    /// Bumped whenever a new queue starts, so an async rebuild of an older
    /// one (restoring at launch, toggling shuffle) can't replace it.
    private var queueGeneration = 0
    /// Set once levelling is changed here, so the saved setting (loaded
    /// asynchronously at launch) doesn't overwrite it.
    private var levellingChanged = false
    /// The item being got ready to play (between load starting and it
    /// going into the player).
    private var pendingItem: AVPlayerItem?
    /// Whether a song is still getting ready to play.
    var isLoading: Bool { pendingItem != nil }
    /// The latest "played" mark sent for a cycle, so the next cycle order
    /// is only asked for once it has landed.
    private var pendingMark: Task<Void, Never>?
    /// Set while a call (or Siri, an alarm…) has the audio: whether to play
    /// again when it's over, and whether we were on headphones or the car
    /// when it began. Any pause clears `resumeAfterInterruption`.
    var inInterruption = false
    var resumeAfterInterruption = false
    var interruptedOnExternalRoute = false
    /// Bumped by each interruption, so a retry from an older one stops.
    var interruptionToken = 0

    /// `system: false` (tests) leaves out the lock screen, remote commands
    /// and the saved queue, which belong to the one real player.
    init(service: MusicService, system: Bool = true) {
        self.service = service
        player.automaticallyWaitsToMinimizeStalling = true
        observePlayback()
        if system {
            setUpRemoteCommands()
            restore()
        }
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
            let order = try await cycleOrder(key, pool: pool, start: start)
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

    /// The rest of a cycle, asked for only after the last "played" mark has
    /// landed (the engine's queue runs calls concurrently), so the song that
    /// just played can't come straight back.
    private func cycleOrder(_ key: String, pool: [Song], start: String?) async throws -> CycleOrder {
        await pendingMark?.value
        return try await service.cycleOrder(collection: key, songIds: pool.map(\.id), start: start)
    }

    /// Records the current song as played in its cycle.
    private func markPlayed() {
        guard let key = state.cycleKey, let song = current else { return }
        let previous = pendingMark
        let service = self.service
        pendingMark = Task {
            await previous?.value
            try? await service.cyclePlayed(collection: key, songId: song.id)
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
        _ = edited()
        let wasEmpty = state.isEmpty
        state.insertNext(song)
        if wasEmpty { load(play: true) } else { save() }
    }

    func addToQueue(_ songs: [Song]) {
        let playable = songs.filter { $0.playbackURL != nil }
        guard !playable.isEmpty else { return }
        _ = edited()
        let wasEmpty = state.isEmpty
        state.append(playable)
        if wasEmpty { load(play: true) } else { save() }
    }

    /// Called by everything that changes the queue or moves in it, so a
    /// rebuild that was waiting on the engine knows it's out of date.
    private func edited() -> Int {
        queueGeneration += 1
        return queueGeneration
    }

    // MARK: - Controls

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        resumeAfterInterruption = false
        player.pause()
        remote?.pause()
        isPlaying = false
        updateNowPlaying()
        save(force: true)
    }

    func resume() {
        guard current != nil else { return }
        if pendingItem != nil {
            // The song is still getting ready; it starts when it is.
            isPlaying = true
            updateNowPlaying()
            return
        }
        if let remote, remote.isLoaded {
            remote.play()
            isPlaying = true
            updateNowPlaying()
            return
        }
        if remote != nil || player.currentItem == nil {
            load(play: true, at: elapsed)
            return
        }
        activateSession()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func next() {
        let generation = edited()
        if state.advance() {
            load(play: true)
        } else if let key = state.cycleKey {
            // A cycle has played out: on to the next one.
            let pool = state.pool
            Task {
                let order = try? await cycleOrder(key, pool: pool, start: nil)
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
        _ = edited()
        if elapsed > 3 || !state.back() {
            seek(to: 0)
        } else {
            load(play: true)
        }
    }

    func skip(to i: Int) {
        _ = edited()
        if state.jump(to: i) { load(play: true) }
    }

    func seek(to seconds: Double) {
        if let remote {
            remote.seek(to: seconds)
            elapsed = seconds
            updateNowPlaying()
            return
        }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateNowPlaying() }
        }
        elapsed = seconds
    }

    /// Shuffle on/off. For a cycle collection, off plays the rest of the
    /// collection in its own order from here, and on goes back to the cycle
    /// (still skipping what has already played in it).
    func setShuffle(_ on: Bool) {
        let generation = edited()
        if case .cycle(let key) = state.source, on, !state.shuffle {
            let pool = state.pool
            let start = current?.id
            Task {
                guard let order = try? await cycleOrder(key, pool: pool, start: start),
                      generation == queueGeneration
                else { return }
                state.startCycle(key, pool: pool, order: songs(order.order, from: pool))
                // It's playing now, so it counts as played in this cycle.
                markPlayed()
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
        _ = edited()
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
        _ = edited()
        state.move(from: from, to: to)
        save()
    }

    func stop() {
        loadToken += 1
        queueGeneration += 1
        pendingItem = nil
        player.replaceCurrentItem(with: nil)
        remote?.stop()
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
        if play { markPlayed() }

        if let remote {
            pendingItem = nil
            player.replaceCurrentItem(with: nil)
            remote.load(at: seconds)
            loadAnalysis(of: song)
            updateNowPlaying()
            save(force: true)
            return
        }

        // Without this, a seek in a variable-bitrate MP3 lands on a guess, and
        // the time the player reports is off from then on, which lyrics show
        // up. It means scanning the file, so it's too slow for a stream.
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL,
        ]))
        item.preferredForwardBufferDuration = 30
        pendingItem = item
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
            await AudioTap.attach(to: item, state: tapState)
            guard token == loadToken else { return }
            // Only now: until this moment the old item may still be audible.
            tapState.set(gainDB: analysis?.gainDb ?? 0)
            player.replaceCurrentItem(with: item)
            pendingItem = nil
            if seconds > 0 {
                await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
            }
            guard token == loadToken else { return }
            // Whether to play is decided now, not when loading began: the
            // listener may have paused (or pressed play) meanwhile.
            if isPlaying {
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
            if remote != nil {
                load(play: true)
                return
            }
            seek(to: 0)
            player.play()
            return
        }
        scrobbleIfDue(force: true)
        next()
    }

    func tick(_ time: CMTime) {
        // (The phone's own player is stopped while a Chromecast plays.)
        if remote == nil { tick(time.seconds) }
    }

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        elapsed = t
        #if DEBUG
        if Int(t * 2) % 10 == 0 {
            let db = { (x: Float) in x > 0 ? String(format: "%.1f", 20 * log10(x)) : "-inf" }
            print("[veyra] playing \(current?.suffix ?? "?") \(current?.title ?? "") at \(Int(t))s of \(Int(duration))s, file: \(current?.isDownloaded == true) gain \(analysis.map { String(format: "%+.1f", $0.gainDb) } ?? "none") dB rms \(db(tapState.currentRMS)) dB peak \(db(tapState.currentPeak)) dB limiter \(db(tapState.currentReduction)) dB cycle \(state.cycleKey ?? "-")")
        }
        #endif
        scrobbleIfDue(force: false)
        if Date().timeIntervalSince(lastSave) > 5 { save() }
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

    // MARK: - Chromecast

    /// Moves playback to `remote`. `adopting`: it's already playing (the app
    /// was away), so find out what rather than start it again.
    func connect(_ remote: RemotePlayer, adopting: Bool = false) {
        guard self.remote == nil else { return }
        loadToken += 1
        pendingItem = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        self.remote = remote
        if !adopting, current != nil { remote.load(at: elapsed) }
        if let current, analysis == nil { loadAnalysis(of: current) }
        updateNowPlaying()
    }

    /// Back to this phone, paused where the TV had got to.
    func disconnectRemote() {
        guard remote != nil else { return }
        remote = nil
        remoteStopped()
    }

    /// The Chromecast stopped, other than by finishing a song.
    func remoteStopped() {
        isPlaying = false
        updateNowPlaying()
        save(force: true)
    }

    func remoteTick(_ time: Double, playing: Bool) {
        if playing != isPlaying {
            isPlaying = playing
            updateNowPlaying()
        }
        tick(time)
    }

    /// The Chromecast is playing `songId`. It moves through its queue by
    /// itself, possibly by several songs while the iPhone was asleep.
    /// `moved` is false if this is the first we've heard from it.
    func remoteMoved(to songId: String, moved: Bool) {
        if let steps = state.steps(to: songId, moved: moved) {
            guard steps > 0 else { return }
            for _ in 0..<steps {
                scrobbleIfDue(force: true)
                guard state.advance() else { break }
                scrobbled = false
                markPlayed()
            }
        } else if let i = state.items.firstIndex(where: { $0.id == songId }), state.jump(to: i) {
            // Someone went back, with the TV's own remote.
            scrobbled = false
        } else {
            return
        }
        guard let song = current else { return }
        // A rebuild the queue was waiting on is out of date now.
        _ = edited()
        elapsed = 0
        duration = Double(song.duration ?? 0)
        loadAnalysis(of: song)
        updateNowPlaying()
        save(force: true)
    }

    private func loadAnalysis(of song: Song) {
        analysis = nil
        Task {
            let measured = try? await service.songAnalysis(id: song.id)
            guard remote != nil, current?.id == song.id else { return }
            analysis = measured ?? nil
        }
    }

    // MARK: - Remembering the queue

    private struct Saved: Codable {
        var queue: PlayQueue
        var elapsed: Double
    }

    private var saveURL: URL { Engine.shared.dataDir.appendingPathComponent("queue.json") }
    private let saveQueue = DispatchQueue(label: "veyra.queue-save", qos: .utility)
    private static let positionKey = "player.position"

    /// Remembers the queue and the place in it. The place is tiny and saved
    /// often; the queue (possibly thousands of songs) only when it changes,
    /// and off the main thread.
    func save(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastSave) > 2 else { return }
        lastSave = Date()
        UserDefaults.standard.set(elapsed, forKey: Self.positionKey)
        guard queueChanged else { return }
        queueChanged = false
        let saved = Saved(queue: state, elapsed: elapsed)
        let url = saveURL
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
        queueChanged = false
        elapsed = UserDefaults.standard.object(forKey: Self.positionKey) as? Double ?? saved.elapsed
        duration = Double(current?.duration ?? 0)
        publishModes()
        updateNowPlaying()
        if let key = state.cycleKey {
            let pool = state.pool
            let start = current?.id
            let generation = queueGeneration
            Task {
                guard let order = try? await cycleOrder(key, pool: pool, start: start),
                      generation == queueGeneration
                else { return }
                let resumeAt = elapsed
                state.startCycle(key, pool: pool, order: songs(order.order, from: pool))
                // The song being resumed counts as played (it may not be, if
                // this rebuild started a new cycle).
                markPlayed()
                elapsed = resumeAt
                updateNowPlaying()
            }
        }
    }
}
