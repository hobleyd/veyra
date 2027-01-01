import Foundation
import GoogleCast
import SwiftUI

/// Plays the queue on a Chromecast. The TV fetches the songs from the server
/// itself, and is given the next `CastQueueChange.length` of them so that it
/// carries on while the iPhone is locked and this app is suspended.
@MainActor
final class CastController: NSObject, ObservableObject, RemotePlayer {
    static let shared = CastController(player: .shared, service: EngineMusicService.shared)

    /// The Chromecast in use, by name.
    @Published private(set) var deviceName: String?
    /// Whether the TV is showing the slideshow, not just playing the music.
    @Published private(set) var showsPhotos = false

    private let player: Player
    private let service: MusicService
    private var session: GCKCastSession?
    private var client: GCKRemoteMediaClient? { session?.remoteMediaClient }
    private var channel: ShowChannel?
    private var show: CastShow?
    private var timer: Timer?

    /// Marks the songs of the latest load, to tell its reports from those of
    /// whatever was on before.
    private var loadID = ""
    /// Set from asking for a load until the TV reports on it.
    private var loading = false
    private var loadRequest: GCKRequest?
    private(set) var isLoaded = false
    private var itemID: UInt?
    /// The songs on the TV's queue, from the playing one on.
    private var onTV: [String] = []
    /// False when we joined something already playing: it has more songs
    /// than `onTV` says.
    private var knowsQueue = true
    private var idleCheck: Task<Void, Never>?
    private var queueCheck: Task<Void, Never>?

    init(player: Player, service: MusicService) {
        self.player = player
        self.service = service
    }

    /// The page the TV shows: Veyra's own, or until it has been registered
    /// with Google (README "Chromecast"), Google's plain one.
    private static let appID = Bundle.main.object(forInfoDictionaryKey: "VeyraCastAppID") as? String
        ?? kGCKDefaultMediaReceiverApplicationID
    private static var hasOwnPage: Bool { appID != kGCKDefaultMediaReceiverApplicationID }

    func start() {
        let options = GCKCastOptions(discoveryCriteria: GCKDiscoveryCriteria(applicationID: Self.appID))
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        options.disableAnalyticsLogging = true
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().sessionManager.add(self)
    }

    // MARK: - RemotePlayer

    var time: Double { client?.approximateStreamPosition() ?? 0 }

    func load(at seconds: Double) {
        let id = UUID().uuidString
        loadID = id
        loading = true
        isLoaded = false
        itemID = nil
        onTV = []
        queueCheck?.cancel()
        knowsQueue = true
        let songs = player.state.upcoming(CastQueueChange.length)
        Task {
            do {
                let items = try await items(for: songs, loadID: id)
                guard id == loadID, let client, !items.isEmpty else { return }
                let queue = GCKMediaQueueDataBuilder(queueType: .generic)
                queue.items = items
                queue.startIndex = 0
                queue.startTime = seconds
                queue.repeatMode = .off
                let request = GCKMediaLoadRequestDataBuilder()
                request.queueData = queue.build()
                request.startTime = seconds
                request.autoplay = NSNumber(value: player.isPlaying)
                onTV = songs.map(\.id)
                loadRequest = client.loadMedia(with: request.build())
                loadRequest?.delegate = self
            } catch {
                guard id == loadID else { return }
                failed(error.localizedDescription)
            }
        }
        show?.songsChanged()
    }

    func play() { client?.play() }

    func pause() { client?.pause() }

    func seek(to seconds: Double) {
        let options = GCKMediaSeekOptions()
        options.interval = seconds
        client?.seek(with: options)
    }

    func stop() {
        loadID = ""
        loading = false
        isLoaded = false
        onTV = []
        client?.stop()
    }

    func queueChanged() {
        queueCheck?.cancel()
        queueCheck = Task {
            // Several changes at once are one, and the TV's list of its own
            // queue can lag behind.
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled || matchQueue() { return }
            }
        }
    }

    // MARK: - The TV's queue

    private func items(for songs: [Song], loadID: String) async throws -> [GCKMediaQueueItem] {
        var sources: [String: CastSource] = [:]
        var items: [GCKMediaQueueItem] = []
        for song in songs {
            let source: CastSource
            if let known = sources[song.id] {
                source = known
            } else {
                source = try await service.castSource(for: song)
                sources[song.id] = source
            }
            guard let url = URL(string: source.url) else { continue }
            let about = GCKMediaMetadata(metadataType: .musicTrack)
            about.setString(song.title, forKey: kGCKMetadataKeyTitle)
            if let artist = song.artist { about.setString(artist, forKey: kGCKMetadataKeyArtist) }
            if let album = song.album { about.setString(album, forKey: kGCKMetadataKeyAlbumTitle) }
            if let cover = source.coverUrl.flatMap(URL.init(string:)) {
                about.addImage(GCKImage(url: cover, width: 600, height: 600))
            }
            let media = GCKMediaInformationBuilder(contentURL: url)
            media.contentID = source.url
            media.streamType = .buffered
            media.contentType = source.contentType
            media.metadata = about
            if let duration = song.duration { media.streamDuration = Double(duration) }
            media.customData = ["songId": song.id, "load": loadID]
            let item = GCKMediaQueueItemBuilder()
            item.mediaInformation = media.build()
            item.autoplay = true
            item.preloadTime = 20
            items.append(item.build())
        }
        return items
    }

    /// Brings what follows the playing song up to date. Returns false if it
    /// has to wait.
    private func matchQueue() -> Bool {
        guard isLoaded, !loading, let client, let itemID else { return false }
        let wants = player.state.upcoming(CastQueueChange.length)
        let change = knowsQueue ? CastQueueChange.between(has: onTV, wants: wants) : .replaceRest(Array(wants.dropFirst()))
        let songs: [Song]
        switch change {
        case .none:
            return true
        case .append(let more):
            songs = more
        case .replaceRest(let rest):
            let queue = client.mediaQueue
            let place = queue.indexOfItem(withID: itemID)
            guard place >= 0 else { return false }
            let after = (UInt(place) + 1..<max(UInt(place) + 1, queue.itemCount)).map { NSNumber(value: queue.itemID(at: $0)) }
            if !after.isEmpty { client.queueRemoveItems(withIDs: after) }
            onTV = Array(onTV.prefix(1))
            knowsQueue = true
            songs = rest
        }
        guard !songs.isEmpty else { return true }
        onTV += songs.map(\.id)
        let id = loadID
        Task {
            guard let items = try? await items(for: songs, loadID: id), id == loadID else { return }
            self.client?.queueInsert(items, beforeItemWithID: kGCKMediaQueueInvalidItemID)
        }
        show?.songsChanged()
        return true
    }

    // MARK: - What the TV reports

    private func heard(_ status: GCKMediaStatus?) {
        guard let status, session != nil else { return }
        if status.playerState == .idle {
            // While loading, that's the last thing stopping.
            guard isLoaded, !loading else { return }
            // It's also briefly idle between songs, and skips one it can't
            // play. Only if it stays that way has it stopped.
            if onTV.count > 1, status.idleReason == .finished || status.idleReason == .error {
                checkStillGoing()
                return
            }
            isLoaded = false
            switch status.idleReason {
            case .finished: player.finishedSong()
            case .error: failed("The Chromecast couldn't play this. It has to be able to reach your server.")
            default: player.remoteStopped()
            }
            return
        }
        guard status.playerState != .unknown,
              let about = status.mediaInformation?.customData as? [String: Any],
              let songId = about["songId"] as? String, let load = about["load"] as? String else { return }
        if loadID.isEmpty { loadID = load } // (already playing when we joined)
        guard load == loadID else { return }
        // Paused while it was loading.
        if loading, !player.isPlaying, status.playerState != .paused { client?.pause() }
        let wasLoading = loading
        loading = false
        isLoaded = true
        if itemID != status.currentItemID {
            let first = itemID == nil
            itemID = status.currentItemID
            if let place = onTV.indices.dropFirst(first ? 0 : 1).first(where: { onTV[$0] == songId }) {
                onTV.removeFirst(place)
            } else {
                onTV = [songId]
                knowsQueue = false
            }
            player.remoteMoved(to: songId, moved: !first)
            queueChanged()
            show?.songsChanged()
        }
        if !wasLoading { tick() }
    }

    /// Catches the music having stopped without our being told: while the
    /// iPhone was asleep, or because the rest of the queue wouldn't play.
    private func checkStillGoing() {
        idleCheck?.cancel()
        idleCheck = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !loading, session != nil else { return }
            let state = client?.mediaStatus?.playerState ?? .idle
            guard state == .idle || state == .unknown else { return }
            isLoaded = false
            player.remoteStopped()
        }
    }

    private func tick() {
        guard isLoaded, !loading, let status = client?.mediaStatus else { return }
        switch status.playerState {
        case .playing, .buffering, .loading: player.remoteTick(time, playing: true)
        case .paused: player.remoteTick(time, playing: false)
        default: break
        }
    }

    private func failed(_ message: String) {
        loading = false
        isLoaded = false
        player.setError(message)
        player.remoteStopped()
    }

    // MARK: - Connecting

    private func connected(_ session: GCKCastSession, resumed: Bool) {
        let returning = player.remote != nil
        self.session = session
        deviceName = session.device.friendlyName ?? "Chromecast"
        session.remoteMediaClient?.add(self)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if !returning {
            loadID = ""
            isLoaded = false
            loading = false
            itemID = nil
            onTV = []
            player.connect(self, adopting: resumed)
        }
        if Self.hasOwnPage, session.device.hasCapabilities(.videoOut) { startShow(on: session) }
        if resumed {
            heard(session.remoteMediaClient?.mediaStatus)
            checkStillGoing()
        }
    }

    private func startShow(on session: GCKCastSession) {
        show?.stop()
        let channel = ShowChannel(namespace: CastMessages.namespace)
        let show = CastShow(player: player, service: service) { [weak channel] text in
            guard let channel, channel.isConnected else { return .gone }
            return channel.sendTextMessage(text, error: nil) ? .sent : .busy
        }
        channel.received = { [weak show] in show?.receive($0) }
        session.add(channel)
        self.channel = channel
        self.show = show
        showsPhotos = true
        show.start()
    }

    private func disconnected() {
        timer?.invalidate()
        timer = nil
        queueCheck?.cancel()
        idleCheck?.cancel()
        show?.stop()
        show = nil
        channel = nil
        showsPhotos = false
        session = nil
        deviceName = nil
        isLoaded = false
        loading = false
        loadID = ""
        player.disconnectRemote()
    }
}

// The Objective-C names are spelled out so that a mismatch is a compile error
// and not a callback that's never called.
extension CastController: GCKSessionManagerListener {
    @objc(sessionManager:didStartCastSession:)
    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKCastSession) {
        connected(session, resumed: false)
    }

    @objc(sessionManager:didResumeCastSession:)
    func sessionManager(_ sessionManager: GCKSessionManager, didResumeCastSession session: GCKCastSession) {
        connected(session, resumed: true)
    }

    @objc(sessionManager:didEndCastSession:withError:)
    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKCastSession, withError error: Error?) {
        disconnected()
    }
}

extension CastController: GCKRemoteMediaClientListener {
    @objc(remoteMediaClient:didUpdateMediaStatus:)
    func remoteMediaClient(_ client: GCKRemoteMediaClient, didUpdate mediaStatus: GCKMediaStatus?) {
        guard client === self.client else { return }
        heard(mediaStatus)
    }
}

extension CastController: GCKRequestDelegate {
    @objc(request:didFailWithError:)
    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        guard request === loadRequest, loading else { return }
        failed("The Chromecast couldn't start playing. It has to be able to reach your server.")
    }
}

/// Carries messages to and from Veyra's page on the TV.
private final class ShowChannel: GCKCastChannel {
    var received: ((String) -> Void)?

    override func didReceiveTextMessage(_ message: String) { received?(message) }
}

/// Google's cast button. It hides itself when there's no Wi-Fi.
struct CastButton: UIViewRepresentable {
    var tint = UIColor.secondaryLabel

    func makeUIView(context: Context) -> GCKUICastButton {
        let button = GCKUICastButton(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        button.tintColor = tint
        return button
    }

    func updateUIView(_ button: GCKUICastButton, context: Context) {}
}
