import AVFoundation
import MediaPlayer
import UIKit

/// The player's part in the rest of the system: the audio session,
/// interruptions (calls, Siri), headphones coming out, and the lock screen,
/// Control Centre, steering-wheel buttons and CarPlay's Now Playing.
extension Player {
    static func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    @discardableResult
    func activateSession() -> Bool {
        (try? AVAudioSession.sharedInstance().setActive(true)) != nil
    }

    func observePlayback() {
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
        observers.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
                self.setError("Playback stopped: the song couldn't be loaded.")
            }
        })
    }

    private func interrupted(_ note: Notification) {
        // A call on the iPhone needn't stop the music on the TV.
        guard remote == nil, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            let wasPlaying = isPlaying
            interruptionToken += 1
            inInterruption = true
            interruptedOnExternalRoute = Self.routeIsExternal(AVAudioSession.sharedInstance().currentRoute)
            if wasPlaying { pause() }
            resumeAfterInterruption = wasPlaying
        case .ended:
            let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            let shouldResume = opts?.contains(.shouldResume) == true && resumeAfterInterruption
            inInterruption = false
            resumeAfterInterruption = false
            if shouldResume { resumeWhenSessionFrees(token: interruptionToken) }
        @unknown default:
            break
        }
    }

    /// Right after a call the phone's audio session can still be letting go,
    /// and activating ours fails ("busy"); playing then makes no sound. So
    /// keep trying for a few seconds before giving up.
    private func resumeWhenSessionFrees(token: Int, attempt: Int = 0) {
        guard token == interruptionToken, !inInterruption, !isPlaying else { return }
        if activateSession() {
            // Headphones or the car went away during the call: don't start
            // playing out of the phone's speaker. Checked only now, once the
            // route has settled after the call.
            if interruptedOnExternalRoute, !Self.routeIsExternal(AVAudioSession.sharedInstance().currentRoute) { return }
            resume()
            return
        }
        guard attempt < 6 else { return }
        let delay = 0.25 * pow(2, Double(attempt)) // 0.25 s … 8 s
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.resumeWhenSessionFrees(token: token, attempt: attempt + 1) }
        }
    }

    /// Headphones unplugged or Bluetooth gone: pause rather than play out of
    /// the phone's speaker. Only when the sound would really end up on the
    /// speaker: calls shuffle Bluetooth between its music and call profiles,
    /// which iOS can also report as the old device going away.
    private func routeChanged(_ note: Notification) {
        guard remote == nil, let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        // A call has the audio; the end of the interruption checks the route.
        if inInterruption { return }
        if let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription,
           !Self.routeIsExternal(previous) { return }
        if Self.routeIsExternal(AVAudioSession.sharedInstance().currentRoute) { return }
        pause()
    }

    /// Whether sound goes anywhere other than the phone's own speaker or
    /// earpiece (headphones, Bluetooth, the car, AirPlay…).
    static func routeIsExternal(_ route: AVAudioSessionRouteDescription) -> Bool {
        route.outputs.contains { $0.portType != .builtInSpeaker && $0.portType != .builtInReceiver }
    }

    func setUpRemoteCommands() {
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

    /// Shows shuffle and repeat as they are on the lock screen and CarPlay.
    func publishModes() {
        let c = MPRemoteCommandCenter.shared()
        c.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        c.changeRepeatModeCommand.currentRepeatType = repeatMode == .off ? .off : repeatMode == .all ? .all : .one
    }

    func updateNowPlaying() {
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
}
