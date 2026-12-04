import CarPlay
import UIKit

/// CarPlay: what's on the phone (playlists, smart lists, albums, artists),
/// so it plays with no signal. Tapping anything starts it and shows Now
/// Playing.
///
/// Needs the com.apple.developer.carplay-audio entitlement to appear in the
/// car (see MORNING.md / README).
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private let music: MusicService = EngineMusicService.shared
    private var interfaceController: CPInterfaceController?
    private var observer: NSObjectProtocol?
    private let playlists = CPListTemplate(title: "Playlists", sections: [])
    private let smart = CPListTemplate(title: "Smart Lists", sections: [])
    private let albums = CPListTemplate(title: "Albums", sections: [])
    private let artists = CPListTemplate(title: "Artists", sections: [])

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController

        playlists.tabTitle = "Playlists"
        playlists.tabImage = UIImage(systemName: "music.note.list")
        smart.tabTitle = "Smart"
        smart.tabImage = UIImage(systemName: "wand.and.stars")
        albums.tabTitle = "Albums"
        albums.tabImage = UIImage(systemName: "square.stack")
        artists.tabTitle = "Artists"
        artists.tabImage = UIImage(systemName: "music.mic")
        for t in [playlists, smart, albums, artists] {
            t.emptyViewTitleVariants = ["Nothing synced yet"]
            t.emptyViewSubtitleVariants = ["Choose music to sync in Veyra on your iPhone."]
        }

        let tabs = Array([playlists, smart, albums, artists].prefix(CPTabBarTemplate.maximumTabCount))
        interfaceController.setRootTemplate(CPTabBarTemplate(templates: tabs), animated: false, completion: nil)
        configureNowPlaying()
        reload()

        observer = NotificationCenter.default.addObserver(forName: .veyraLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        self.interfaceController = nil
    }

    // MARK: - Lists

    private var reloadTask: Task<Void, Never>?

    private func reload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            let music = EngineMusicService.shared
            async let pl = music.libraryItems(kind: "playlist")
            async let sm = music.libraryItems(kind: "smart")
            async let al = music.libraryAlbums(artistId: nil)
            async let ar = music.libraryArtists()
            let (p, s, a, r) = ((try? await pl) ?? [], (try? await sm) ?? [], (try? await al) ?? [], (try? await ar) ?? [])
            guard let self, !Task.isCancelled else { return }

            let shuffleAll = CPListItem(text: "Shuffle All", detailText: nil, image: UIImage(systemName: "shuffle"))
            shuffleAll.handler = { [weak self] _, done in
                self?.play({ try await $0.librarySongs() }, from: .cycle(Collection.library), done: done)
            }
            playlists.updateSections([
                CPListSection(items: [shuffleAll]),
                CPListSection(items: limit(p.filter { $0.downloaded > 0 }.map(itemRow), reserving: 1)),
            ])
            smart.updateSections([CPListSection(items: limit(s.filter { $0.downloaded > 0 }.map(itemRow)))])
            albums.updateSections([CPListSection(items: limit(a.map(albumRow)))])
            artists.updateSections([CPListSection(items: limit(r.map(artistRow)))])
        }
    }

    /// Head units cap the rows in a list (across all its sections).
    private func limit(_ items: [CPListItem], reserving taken: Int = 0) -> [CPListItem] {
        Array(items.prefix(max(0, CPListTemplate.maximumItemCount - taken)))
    }

    private func image(_ path: String?) -> UIImage? {
        Artwork.cached(path: path, url: nil)
    }

    private func itemRow(_ item: SyncItem) -> CPListItem {
        let row = CPListItem(text: item.name, detailText: "\(item.downloaded) songs",
                             image: image(item.coverPath) ?? UIImage(systemName: item.kind == "smart" ? "wand.and.stars" : "music.note.list"))
        row.accessoryType = .none
        row.handler = { [weak self] _, done in
            // Playlists and smart lists play in shuffle cycles, as on the phone.
            self?.play({ try await $0.libraryItemSongs(id: item.id) }, from: .cycle(Collection.of(item)), done: done)
        }
        return row
    }

    private func albumRow(_ album: Album) -> CPListItem {
        let row = CPListItem(text: album.name, detailText: album.artist,
                             image: image(album.coverPath) ?? UIImage(systemName: "square.stack"))
        row.handler = { [weak self] _, done in
            self?.play({ try await $0.libraryAlbumSongs(id: album.id) }, from: .album, done: done)
        }
        return row
    }

    private func artistRow(_ artist: Artist) -> CPListItem {
        let row = CPListItem(text: artist.name, detailText: "\(artist.songCount ?? 0) songs",
                             image: image(artist.coverPath) ?? UIImage(systemName: "music.mic"))
        row.accessoryType = .disclosureIndicator
        row.handler = { [weak self] _, done in
            self?.showArtist(artist, done: done)
        }
        return row
    }

    private func showArtist(_ artist: Artist, done: @escaping () -> Void) {
        Task { [weak self] in
            guard let self else { return done() }
            let albums = (try? await music.libraryAlbums(artistId: artist.id)) ?? []
            let shuffle = CPListItem(text: "Shuffle \(artist.name)", detailText: nil, image: UIImage(systemName: "shuffle"))
            shuffle.handler = { [weak self] _, done in
                self?.play({ try await $0.libraryArtistSongs(id: artist.id) }, from: .cycle(Collection.artist(artist.id)), done: done)
            }
            let list = CPListTemplate(title: artist.name, sections: [
                CPListSection(items: [shuffle]),
                CPListSection(items: limit(albums.map(albumRow), reserving: 1)),
            ])
            interfaceController?.pushTemplate(list, animated: true, completion: nil)
            done()
        }
    }

    private func play(_ fetch: @escaping (MusicService) async throws -> [Song], from source: PlaySource,
                      done: @escaping () -> Void) {
        let music = self.music
        Task {
            let songs = (try? await fetch(music)) ?? []
            if !songs.isEmpty {
                Player.shared.play(songs, from: source)
                showNowPlaying()
            }
            done()
        }
    }

    // MARK: - Now Playing

    private func configureNowPlaying() {
        let np = CPNowPlayingTemplate.shared
        let shuffle = CPNowPlayingShuffleButton { _ in
            MainActor.assumeIsolated { Player.shared.setShuffle(!Player.shared.shuffle) }
        }
        let repeatButton = CPNowPlayingRepeatButton { _ in
            MainActor.assumeIsolated { Player.shared.cycleRepeat() }
        }
        np.updateNowPlayingButtons([shuffle, repeatButton])
        np.isUpNextButtonEnabled = false
        np.isAlbumArtistButtonEnabled = false
    }

    private func showNowPlaying() {
        guard let ic = interfaceController else { return }
        if ic.topTemplate === CPNowPlayingTemplate.shared { return }
        ic.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }
}
