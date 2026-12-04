import AVFoundation
import Combine
import MediaPlayer
import UIKit

enum RepeatMode: String, Codable {
    case off, all, one
}

/// Plays a queue of songs from their downloaded files (or streams them when
/// they haven't been synced), and keeps the lock screen, Control Centre,
/// headphones, the car's buttons and CarPlay's Now Playing screen in step.
///
/// Lives for the whole process and is set up by the AppDelegate, not by a
/// scene: CarPlay can start the app with no phone screen at all.
@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    @Published private(set) var queue: [Song] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var shuffle = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var lastError: String?

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }

    private let player = AVPlayer()
    /// The queue in its own order, for turning shuffle off again.
    private var original: [Song] = []
    private var timeObserver: Any?
    private var observers: [NSObjectProtocol] = []
    private var itemStatus: NSKeyValueObservation?
    private var scrobbled = false
    private var artworkFor: String?
    private var lastSave = Date.distantPast

    private init() {
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
                self.finishedSong()
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.interrupted(note) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.routeChanged(note) }
        })
        observers.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastError = "Playback stopped: the song couldn't be loaded." }
        })
        setUpRemoteCommands()
        restore()
    }

    // MARK: - Audio session

    static func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    private func activateSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    // MARK: - Controls

    /// Replaces the queue and starts playing.
    func play(_ songs: [Song], startAt: Int = 0, shuffled: Bool = false) {
        // Positions, not values: a playlist can hold the same song twice.
        var playable: [Song] = []
        var startPos = 0
        for (i, song) in songs.enumerated() where song.playbackURL != nil {
            if i <= startAt { startPos = playable.count }
            playable.append(song)
        }
        guard !playable.isEmpty else {
            lastError = "Nothing here can be played offline yet. Sync it first."
            return
        }
        original = playable
        shuffle = shuffled
        if shuffled {
            if startAt > 0 {
                var rest = playable
                let first = rest.remove(at: startPos)
                queue = [first] + rest.shuffled()
            } else {
                queue = playable.shuffled()
            }
            index = 0
        } else {
            queue = playable
            index = startPos
        }
        publishModes()
        load(play: true)
    }

    func playNext(_ song: Song) {
        guard song.playbackURL != nil else { return }
        if queue.isEmpty { play([song]); return }
        queue.insert(song, at: index + 1)
        if shuffle { original.append(song) } else { original = queue }
        save()
    }

    func addToQueue(_ songs: [Song]) {
        let playable = songs.filter { $0.playbackURL != nil }
        if queue.isEmpty { play(playable); return }
        queue.append(contentsOf: playable)
        original.append(contentsOf: playable)
        save()
    }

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
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1
        } else if repeatMode == .all {
            index = 0
        } else {
            pause()
            player.seek(to: .zero)
            return
        }
        load(play: true)
    }

    /// Back to the start of the song, or the previous one if it only just
    /// started.
    func previous() {
        guard !queue.isEmpty else { return }
        if elapsed > 3 || index == 0 {
            seek(to: 0)
        } else {
            index -= 1
            load(play: true)
        }
    }

    func skip(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        load(play: true)
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateNowPlaying() }
        }
        elapsed = seconds
    }

    func setShuffle(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        guard let now = current else { return }
        if on {
            var rest = queue
            rest.remove(at: index)
            queue = [now] + rest.shuffled()
            index = 0
        } else {
            queue = original
            index = original.firstIndex(of: now) ?? 0
        }
        publishModes()
        save()
    }

    func cycleRepeat() {
        setRepeat(repeatMode == .off ? .all : repeatMode == .all ? .one : .off)
    }

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        publishModes()
        save()
    }

    /// Shows shuffle and repeat as they are on the lock screen and CarPlay.
    private func publishModes() {
        let c = MPRemoteCommandCenter.shared()
        c.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        c.changeRepeatModeCommand.currentRepeatType = repeatMode == .off ? .off : repeatMode == .all ? .all : .one
    }

    func removeFromQueue(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(index)
        let before = offsets.filter { $0 < index }.count
        let removed = offsets.map { queue[$0] }
        queue.remove(atOffsets: offsets)
        // Keep the unshuffled order in step, so turning shuffle off doesn't
        // bring removed songs back.
        if shuffle {
            for song in removed {
                if let i = original.firstIndex(of: song) { original.remove(at: i) }
            }
        } else {
            original = queue
        }
        if queue.isEmpty {
            stop()
            return
        }
        let newIndex = index - before
        if removingCurrent && newIndex >= queue.count {
            // The current song was the last: stop at the end, as a queue
            // running out does, rather than jumping back.
            index = queue.count - 1
            load(play: false)
            player.seek(to: .zero)
            pause()
        } else {
            index = max(0, min(newIndex, queue.count - 1))
            if removingCurrent { load(play: isPlaying) }
        }
        save()
    }

    func moveInQueue(from: IndexSet, to: Int) {
        guard current != nil else { return }
        // Follow the current song by position (it may be in the queue twice).
        var positions = Array(queue.indices)
        positions.move(fromOffsets: from, toOffset: to)
        queue.move(fromOffsets: from, toOffset: to)
        index = positions.firstIndex(of: index) ?? 0
        if !shuffle { original = queue }
        save()
    }

    func stop() {
        player.replaceCurrentItem(with: nil)
        queue = []
        original = []
        index = 0
        isPlaying = false
        elapsed = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        save(force: true)
    }

    // MARK: - Loading

    private func load(play: Bool, at seconds: Double = 0) {
        guard let song = current else { return }
        guard let url = song.playbackURL else {
            // Offline and not downloaded: move on rather than stop dead.
            if index + 1 < queue.count {
                index += 1
                load(play: play)
            } else {
                lastError = "“\(song.title)” isn't downloaded."
            }
            return
        }
        lastError = nil
        scrobbled = false
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        itemStatus = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                #if DEBUG
                print("[veyra] item status \(item.status.rawValue) \(item.error?.localizedDescription ?? "")")
                #endif
                if item.status == .failed {
                    self.lastError = item.error?.localizedDescription ?? "The song couldn't be played."
                }
                let d = item.duration.seconds
                if d.isFinite, d > 0 { self.duration = d; self.updateNowPlaying() }
            }
        }
        player.replaceCurrentItem(with: item)
        elapsed = seconds
        duration = Double(song.duration ?? 0)
        if seconds > 0 {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        }
        if play {
            activateSession()
            player.play()
            isPlaying = true
        }
        updateNowPlaying()
        save(force: true)
    }

    private func finishedSong() {
        if repeatMode == .one {
            seek(to: 0)
            player.play()
            return
        }
        scrobbleIfDue(force: true)
        next()
    }

    private func tick(_ time: CMTime) {
        let t = time.seconds
        guard t.isFinite else { return }
        elapsed = t
        #if DEBUG
        if Int(t * 2) % 10 == 0 { print("[veyra] playing \(current?.suffix ?? "?") \(current?.title ?? "") at \(Int(t))s of \(Int(duration))s, file: \(current?.isDownloaded == true)") }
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
        Task.detached { _ = try? await Engine.shared.call("scrobble", ["id": song.id, "time": time], as: Bool.self) }
    }

    // MARK: - Interruptions

    private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            isPlaying = false
            updateNowPlaying()
        case .ended:
            let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            if opts?.contains(.shouldResume) == true { resume() }
        @unknown default:
            break
        }
    }

    /// Headphones unplugged or Bluetooth gone: pause rather than play out of
    /// the phone's speaker.
    private func routeChanged(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        pause()
    }

    // MARK: - Lock screen, Control Centre, car

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
        c.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.setShuffle(e.shuffleType != .off) }
            return .success
        }
        c.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated {
                self?.setRepeat(e.repeatType == .off ? .off : e.repeatType == .one ? .one : .all)
            }
            return .success
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let song = current else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let a = song.artist { info[MPMediaItemPropertyArtist] = a }
        if let a = song.album { info[MPMediaItemPropertyAlbumTitle] = a }
        if let old = center.nowPlayingInfo, artworkFor == song.id, let art = old[MPMediaItemPropertyArtwork] {
            info[MPMediaItemPropertyArtwork] = art
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        if artworkFor != song.id { loadArtwork(for: song) }
    }

    private func loadArtwork(for song: Song) {
        artworkFor = song.id
        Task {
            guard let image = await Artwork.image(path: song.coverPath, url: song.coverUrl) else { return }
            guard self.current?.id == song.id else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = art
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    // MARK: - Remembering the queue

    private struct Saved: Codable {
        var queue: [Song]
        var original: [Song]
        var index: Int
        var elapsed: Double
        var shuffle: Bool
        var repeatMode: RepeatMode
    }

    private var saveURL: URL { Engine.shared.dataDir.appendingPathComponent("queue.json") }
    private let saveQueue = DispatchQueue(label: "veyra.queue-save", qos: .utility)

    func save(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastSave) > 2 else { return }
        lastSave = Date()
        let saved = Saved(queue: queue, original: original, index: index, elapsed: elapsed,
                          shuffle: shuffle, repeatMode: repeatMode)
        let url = saveURL
        // Off the main thread: "Shuffle Everything" can queue thousands of songs.
        saveQueue.async {
            if let data = try? JSONEncoder().encode(saved) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Puts back the queue from last time, paused, so "play" in the car
    /// carries on where it left off.
    private func restore() {
        guard let data = try? Data(contentsOf: saveURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.queue.indices.contains(saved.index) else { return }
        queue = saved.queue
        original = saved.original.isEmpty ? saved.queue : saved.original
        index = saved.index
        elapsed = saved.elapsed
        shuffle = saved.shuffle
        repeatMode = saved.repeatMode
        duration = Double(current?.duration ?? 0)
        publishModes()
        updateNowPlaying()
    }
}

/// Cover art from the downloaded file, or the server, with a small cache.
enum Artwork {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 300
        return c
    }()

    static func cached(path: String?, url: String?) -> UIImage? {
        if let key = path ?? url, let hit = cache.object(forKey: key as NSString) { return hit }
        if let local = Engine.shared.resolveLocal(path), let image = UIImage(contentsOfFile: local.path) {
            cache.setObject(image, forKey: (path ?? local.path) as NSString)
            return image
        }
        return nil
    }

    static func image(path: String?, url: String?) async -> UIImage? {
        if let hit = cached(path: path, url: url) { return hit }
        guard let url, let u = URL(string: url) else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: u),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: url as NSString)
        return image
    }
}
