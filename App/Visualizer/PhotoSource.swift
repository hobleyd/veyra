import Photos
import UIKit

/// Photos for the slideshow, from the iPhone's photo library, a Jellyfin
/// server, both, or an Immich server: at random, or to go with the song
/// that's playing (its year, or what its title and lyrics mention).
@MainActor
final class PhotoSource {
    struct Album: Identifiable {
        let id: String
        let name: String
    }

    /// Which photos to show.
    struct Choice: Equatable {
        var place: PhotoPlace = .iPhone
        var albumID: String?
        var jellyfinAlbum: String?
        var login: JellyfinLogin?
        var immich: ImmichKey?
        var immichAlbum: String?
        var match: PhotoMatch = .off

        /// What the settings say.
        @MainActor static var current: Choice {
            let settings = VisualizerSettings.shared
            let key = ImmichKey.savedKey()
            let immich = settings.immichAddress.isEmpty || key.isEmpty ? nil : ImmichKey(url: settings.immichAddress, key: key)
            return Choice(place: settings.photoPlace, albumID: settings.albumID,
                          jellyfinAlbum: settings.jellyfinAlbum, login: JellyfinAccount.shared.login,
                          immich: immich, immichAlbum: settings.immichAlbum, match: settings.photoMatch)
        }
    }

    private let account: JellyfinAccount
    private let playing: () -> Song?
    private let lyricsOf: (Song) async -> [String]
    private var choice = Choice()
    /// Ids of the next photos from Jellyfin or Immich, last first.
    private var ids: [String] = []
    /// What `ids` and `assets` were chosen for: the song when they go with it.
    private var dealtFor: String?
    /// Photos shown lately, so a song's best matches don't come round again and again.
    private var shown: [String] = []
    /// iPhone photos that go with the song, found in Phwoto's index, next first.
    private var phoneMatches: [String] = []
    /// Whether the next iPhone photo is one of those, or one at random.
    private var matchTurn = true

    private var assets: PHFetchResult<PHAsset>?
    private var deck = ShuffleDeck(count: 0)
    private var skipsScreenshots = true

    init(account: JellyfinAccount? = nil, playing: (() -> Song?)? = nil, lyrics: ((Song) async -> [String])? = nil) {
        self.account = account ?? .shared
        self.playing = playing ?? { Player.shared.current }
        lyricsOf = lyrics ?? { song in
            (try? await EngineMusicService.shared.lyrics(for: song).lines.map(\.text)) ?? []
        }
    }

    static var isAllowed: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Asks for the photo library if it hasn't been asked for yet. Returns
    /// whether we may read it (all of it, or the photos the listener picked).
    @discardableResult
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Favourites, then the listener's own albums by name.
    static func albums() -> [Album] {
        guard isAllowed else { return [] }
        var found: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil)
            .enumerateObjects { album, _, _ in
                found.append(Album(id: album.localIdentifier, name: album.localizedTitle ?? "Favourites"))
            }
        var own: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            .enumerateObjects { album, _, _ in
                own.append(Album(id: album.localIdentifier, name: album.localizedTitle ?? "Untitled"))
            }
        return found + own.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func open(_ choice: Choice) {
        self.choice = choice
        ids = []
        assets = nil
        dealtFor = nil
        if choice.place.includesIPhone { open(albumID: choice.albumID, year: nil) }
    }

    /// The song the photos are to go with, if they are: for its year, one
    /// that has a year; for its words, only from Immich.
    private var matching: Song? {
        guard let song = playing() else { return nil }
        switch choice.match {
        case .off: return nil
        case .year: return song.year == nil ? nil : song
        case .words: return choice.place.includesImmich || (choice.place.includesIPhone && PhwotoIndex.exists) ? song : nil
        }
    }

    /// Starts again when the song the photos go with changes.
    private func follow() async {
        let song = matching
        guard song?.id != dealtFor else { return }
        dealtFor = song?.id
        ids = []
        phoneMatches = []
        matchTurn = true
        if choice.place.includesIPhone {
            let year = choice.match == .year ? song?.year : nil
            open(albumID: choice.albumID, year: year)
            // None from that year: any will do.
            if year != nil, assets?.count == 0 { open(albumID: choice.albumID, year: nil) }
            if let song, choice.match == .words { await matchOnIPhone(song) }
        }
    }

    /// The iPhone's photos of what the song's title and lyrics mention, from
    /// Phwoto's index, in the album chosen if there is one.
    private func matchOnIPhone(_ song: Song) async {
        guard Self.isAllowed else { return }
        let lyrics = await lyricsOf(song)
        guard let words = try? await EngineMusicService.shared.songWords(title: song.title, lyrics: lyrics) else { return }
        let searches = (words.title.map { [(text: $0, count: 5)] } ?? []) + words.words.map { (text: $0, count: 3) }
        let seen = Set(shown)
        var found = await Task.detached(priority: .utility) { PhwotoIndex.matches(searches, shown: seen) }.value
        if let albumID = choice.albumID, !found.isEmpty,
           let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "localIdentifier IN %@", found)
            var inAlbum = Set<String>()
            PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in inAlbum.insert(asset.localIdentifier) }
            found = found.filter(inAlbum.contains)
        }
        // (Still the same song.)
        if dealtFor == song.id { phoneMatches = found }
    }

    private func remember(_ id: String) {
        shown.removeAll { $0 == id }
        shown.append(id)
        if shown.count > 300 { shown.removeFirst(shown.count - 300) }
    }

    /// Opens an album, or the whole library for nil (or an album that has
    /// since been deleted), only photos taken in `year` if it's given.
    private func open(albumID: String?, year: Int?) {
        guard Self.isAllowed else { return }
        let album = albumID.flatMap {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        var options: PHFetchOptions?
        if let year, let start = Calendar.current.date(from: DateComponents(year: year)),
           let end = Calendar.current.date(from: DateComponents(year: year + 1)) {
            options = PHFetchOptions()
            options?.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        }
        let result = album.map { PHAsset.fetchAssets(in: $0, options: options) }
            ?? PHAsset.fetchAssets(with: .image, options: options)
        assets = result
        deck = ShuffleDeck(count: result.count)
        // Screenshots are clutter in the whole library, but in an album
        // someone put them there.
        skipsScreenshots = album == nil
    }

    /// The next photo, or nil if there are none (or none that will load).
    func next() async -> CGImage? {
        await follow()
        switch choice.place {
        case .iPhone: return await nextOnIPhone()
        case .jellyfin: return await nextOnJellyfin()
        case .immich: return await nextOnImmich()
        case .both:
            // Either does for the other when it has none.
            if Bool.random() {
                if let photo = await nextOnIPhone() { return photo }
                return await nextOnJellyfin()
            }
            if let photo = await nextOnJellyfin() { return photo }
            return await nextOnIPhone()
        }
    }

    private func nextOnJellyfin() async -> CGImage? {
        guard let login = choice.login else { return nil }
        for _ in 0..<3 {
            do {
                if ids.isEmpty {
                    let year = choice.match == .year ? matching?.year : nil
                    if let year { ids = try await account.service.jellyfinRandom(login, album: choice.jellyfinAlbum, year: year) }
                    if ids.isEmpty { ids = try await account.service.jellyfinRandom(login, album: choice.jellyfinAlbum, year: nil) }
                }
                guard let id = ids.popLast() else { return nil }
                let data = try await account.service.jellyfinPhoto(login, id: id)
                if let image = UIImage(data: data), let upright = await Self.upright(image) { return upright }
            } catch {
                account.failed(error, with: login)
                if account.login != login { choice.login = nil; return nil }
            }
        }
        return nil
    }

    private func nextOnImmich() async -> CGImage? {
        guard let immich = choice.immich else { return nil }
        let service = account.service
        for _ in 0..<3 {
            do {
                if ids.isEmpty { ids = try await immichDeck(immich).reversed() }
                guard let id = ids.popLast() else { return nil }
                remember(id)
                let data = try await service.immichPhoto(immich, id: id)
                if let image = UIImage(data: data), let upright = await Self.upright(image) { return upright }
            } catch {
                // A key that doesn't work won't next time either.
                if (error as? EngineError)?.code == 401 { return nil }
            }
        }
        return nil
    }

    /// The next photos from Immich, in order: random ones, or ones from the
    /// song's year, or the song's matches taking turns with random ones.
    private func immichDeck(_ immich: ImmichKey) async throws -> [String] {
        let service = account.service
        let album = choice.immichAlbum
        let random = { try await service.immichRandom(immich, album: album, year: nil) }
        guard let song = matching else { return try await random() }
        if choice.match == .year {
            let found = try await service.immichRandom(immich, album: album, year: song.year)
            return found.isEmpty ? try await random() : found
        }
        let lyrics = await lyricsOf(song)
        let matches = (try? await service.immichMatches(immich, title: song.title, lyrics: lyrics, album: album, shown: shown)) ?? []
        return Self.mixed(matches, try await random())
    }

    /// Matches taking turns with others, so a poor match isn't all there is.
    static func mixed(_ matches: [String], _ others: [String]) -> [String] {
        var rest = others.filter { !matches.contains($0) }.makeIterator()
        var out: [String] = []
        for id in matches {
            out.append(id)
            if let other = rest.next() { out.append(other) }
        }
        while let other = rest.next() { out.append(other) }
        return out
    }

    private func nextOnIPhone() async -> CGImage? {
        // A match, then one at random, and so on.
        matchTurn.toggle()
        while !matchTurn, !phoneMatches.isEmpty {
            let id = phoneMatches.removeFirst()
            remember(id)
            if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
               let image = await Self.load(asset), let upright = await Self.upright(image) { return upright }
        }
        guard let assets else { return nil }
        var failures = 0
        for _ in 0..<min(assets.count, 200) {
            guard let i = deck.deal() else { return nil }
            let asset = assets.object(at: i)
            guard asset.mediaType == .image,
                  !(skipsScreenshots && asset.mediaSubtypes.contains(.photoScreenshot)) else { continue }
            if let image = await Self.load(asset), let upright = await Self.upright(image) { return upright }
            failures += 1
            if failures == 5 { return nil }
        }
        return nil
    }

    /// The photo at screen size. One kept in iCloud is fetched on Wi-Fi;
    /// on mobile data the smaller copy on the phone does.
    private static func load(_ asset: PHAsset) async -> UIImage? {
        if let full = await request(asset, mode: .highQualityFormat, network: !SyncMonitor.shared.onMobileData) {
            return full
        }
        return await request(asset, mode: .fastFormat, network: false)
    }

    private static func request(_ asset: PHAsset, mode: PHImageRequestOptionsDeliveryMode, network: Bool) async -> UIImage? {
        let options = PHImageRequestOptions()
        // Both modes used here call back exactly once (opportunistic doesn't).
        options.deliveryMode = mode
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = network
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: 1_800, height: 1_800), contentMode: .aspectFit, options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// Redrawn the right way up in plain 8-bit colour, which is what a Metal
    /// texture needs. Off the main thread, so the picture doesn't stutter.
    nonisolated static func upright(_ image: UIImage) async -> CGImage? {
        await Task.detached(priority: .utility) {
            guard image.size.width > 0, image.size.height > 0 else { return nil }
            let scale = min(1, 2_048 / max(image.size.width, image.size.height))
            let size = CGSize(width: max(1, (image.size.width * scale).rounded()),
                              height: max(1, (image.size.height * scale).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }.cgImage
        }.value
    }
}
