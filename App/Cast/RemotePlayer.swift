/// Something that plays the queue in this phone's place: a Chromecast.
/// `Player` tells it what to do, and it reports back with `remoteTick`,
/// `remoteMoved`, `finishedSong` and `remoteStopped`.
@MainActor
protocol RemotePlayer: AnyObject {
    var time: Double { get }
    /// Whether it has a song, so `play` would do something.
    var isLoaded: Bool { get }
    /// Starts on the player's current song and what follows it, playing if
    /// the player is.
    func load(at seconds: Double)
    func play()
    func pause()
    func seek(to seconds: Double)
    func stop()
    /// What's coming up may have changed.
    func queueChanged()
}
