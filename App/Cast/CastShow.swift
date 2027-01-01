import Combine
import UIKit

/// The phone's half of the slideshow on a Chromecast: sends the page on the
/// TV the settings, the photos it asks for, and the levels and lyrics of the
/// songs coming up. They go straight to the TV over Cast's encrypted
/// connection.
@MainActor
final class CastShow {
    enum Sending { case sent, busy, gone }

    /// How many songs ahead to send, for when the iPhone is locked.
    static let songsAhead = 10

    private let player: Player
    private let service: MusicService
    private let transmit: (String) -> Sending
    private let settings = VisualizerSettings.shared
    private let photos = PhotoSource()
    private let lyrics: LyricsModel

    private var opening: Task<Void, Never>?
    private var songWork: Task<Void, Never>?
    private var photoWork: Task<Void, Never>?
    private var settingsChanges: AnyCancellable?
    private var showing = PhotoSource.Choice()
    private var showedLyrics = true
    private var messageID = 0
    /// Songs the page has, oldest first. It forgets old ones too.
    private var levelsSent: [String] = []
    private var lyricsSent: [String] = []

    init(player: Player, service: MusicService, transmit: @escaping (String) -> Sending) {
        self.player = player
        self.service = service
        self.transmit = transmit
        lyrics = LyricsModel(service: service)
    }

    func start() {
        showing = .current
        showedLyrics = settings.showsLyrics
        opening = Task {
            if showing.place.includesIPhone { await PhotoSource.requestAccess() }
            photos.open(showing)
        }
        // (The change is announced just before it's made.)
        settingsChanges = settings.objectWillChange.merge(with: JellyfinAccount.shared.objectWillChange)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
        sendSettings()
        songsChanged()
    }

    func stop() {
        opening?.cancel()
        songWork?.cancel()
        photoWork?.cancel()
        settingsChanges = nil
    }

    // MARK: - From the TV

    private struct Request: Decodable {
        let type: String
        var count: Int?
    }

    func receive(_ text: String) {
        guard let request = try? JSONDecoder().decode(Request.self, from: Data(text.utf8)) else { return }
        switch request.type {
        case "ready":
            // The page has just opened, so it has nothing yet.
            levelsSent = []
            lyricsSent = []
            sendSettings()
            songsChanged()
        case "wantPhotos":
            sendPhotos(min(5, max(1, request.count ?? 1)))
        default:
            break
        }
    }

    // MARK: - To the TV

    private func settingsChanged() {
        if showing != .current {
            showing = .current
            photos.open(showing)
        }
        if settings.showsLyrics != showedLyrics {
            showedLyrics = settings.showsLyrics
            songsChanged()
        }
        sendSettings()
    }

    private func sendSettings() {
        let calm = UIAccessibility.isReduceMotionEnabled ? 0.25 : 1
        let message: [String: Any] = [
            "type": "settings", "effect": settings.effect.rawValue, "intensity": settings.intensity * calm,
            "seconds": settings.secondsPerPhoto, "lyrics": settings.showsLyrics,
        ]
        Task { await send(message) }
    }

    /// Sends what the page doesn't have yet of the songs coming up, the
    /// playing one first.
    func songsChanged() {
        songWork?.cancel()
        songWork = Task {
            var songs: [Song] = []
            for song in player.state.upcoming(Self.songsAhead) where !songs.contains(where: { $0.id == song.id }) {
                songs.append(song)
            }
            for song in songs {
                if Task.isCancelled { return }
                await sendLevels(of: song)
                // Saved or looked up only; generating can take a while, so
                // it waits until the rest is done.
                await sendLyrics(of: song)
            }
            guard let now = songs.first, settings.showsLyrics, !lyricsSent.contains(now.id), !Task.isCancelled else { return }
            await lyrics.load(now)
            guard !Task.isCancelled, !lyrics.lines.isEmpty else { return }
            await send(lyrics.lines, generated: lyrics.isGenerated, of: now)
        }
    }

    private func sendLevels(of song: Song) async {
        guard !levelsSent.contains(song.id), let levels = try? await service.songBands(id: song.id),
              !Task.isCancelled else { return }
        let bands = await Task.detached { Data(levels.bands).base64EncodedString() }.value
        guard await send(["type": "song", "id": song.id, "hz": levels.hz, "bands": bands]) else { return }
        remember(song.id, in: &levelsSent)
    }

    private func sendLyrics(of song: Song) async {
        guard settings.showsLyrics, !lyricsSent.contains(song.id),
              let found = try? await service.lyrics(for: song), found.source != .none, !Task.isCancelled else { return }
        await send(found.lines, generated: found.source == .generated, of: song)
    }

    private func send(_ lines: [LyricLine], generated: Bool, of song: Song) async {
        let message: [String: Any] = [
            "type": "song", "id": song.id, "generated": generated,
            "lyrics": lines.map { ["time": $0.time, "text": $0.text] as [String: Any] },
        ]
        if await send(message) { remember(song.id, in: &lyricsSent) }
    }

    private func remember(_ id: String, in list: inout [String]) {
        list.append(id)
        if list.count > Self.songsAhead + 2 { list.removeFirst() }
    }

    private func sendPhotos(_ count: Int) {
        guard photoWork == nil, let opening else { return }
        photoWork = Task {
            await opening.value
            for _ in 0..<count {
                guard !Task.isCancelled, let picture = await nextPicture(),
                      let jpeg = await Self.jpeg(picture) else { break }
                guard await send(["type": "photo", "jpeg": jpeg]) else { break }
            }
            photoWork = nil
        }
    }

    private func nextPicture() async -> CGImage? {
        if let photo = await photos.next() { return photo }
        guard let song = player.current,
              let cover = await Artwork.image(path: song.coverPath, url: song.coverUrl) else { return nil }
        return await PhotoSource.upright(cover)
    }

    /// Small enough to send quickly, and as much as the page draws.
    private nonisolated static func jpeg(_ picture: CGImage) async -> String? {
        await Task.detached(priority: .utility) {
            let scale = min(1, 1_280 / CGFloat(max(picture.width, picture.height)))
            let size = CGSize(width: max(1, (CGFloat(picture.width) * scale).rounded()),
                              height: max(1, (CGFloat(picture.height) * scale).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.75) { _ in
                UIImage(cgImage: picture).draw(in: CGRect(origin: .zero, size: size))
            }.base64EncodedString()
        }.value
    }

    /// Sends it in parts, waiting when the connection is full. Returns
    /// whether it all went.
    @discardableResult
    private func send(_ message: [String: Any]) async -> Bool {
        messageID += 1
        for part in CastMessages.parts(of: message, id: messageID) {
            var tries = 0
            while true {
                switch transmit(part) {
                case .sent: break
                case .gone: return false
                case .busy:
                    tries += 1
                    guard tries < 100, !Task.isCancelled else { return false }
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                break
            }
            await Task.yield()
        }
        return true
    }
}
