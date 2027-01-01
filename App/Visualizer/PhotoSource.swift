import Photos
import UIKit

/// Random photos for the slideshow, from the iPhone's photo library, a
/// Jellyfin server, or both.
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

        /// What the settings say.
        @MainActor static var current: Choice {
            let settings = VisualizerSettings.shared
            return Choice(place: settings.photoPlace, albumID: settings.albumID,
                          jellyfinAlbum: settings.jellyfinAlbum, login: JellyfinAccount.shared.login)
        }
    }

    private let account: JellyfinAccount
    private var choice = Choice()
    /// Ids of the next photos from Jellyfin.
    private var ids: [String] = []

    private var assets: PHFetchResult<PHAsset>?
    private var deck = ShuffleDeck(count: 0)
    private var skipsScreenshots = true

    init(account: JellyfinAccount? = nil) {
        self.account = account ?? .shared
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
        if choice.place.includesIPhone { open(albumID: choice.albumID) }
    }

    /// Opens an album, or the whole library for nil (or an album that has
    /// since been deleted).
    private func open(albumID: String?) {
        guard Self.isAllowed else { return }
        let album = albumID.flatMap {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        let result = album.map { PHAsset.fetchAssets(in: $0, options: nil) }
            ?? PHAsset.fetchAssets(with: .image, options: nil)
        assets = result
        deck = ShuffleDeck(count: result.count)
        // Screenshots are clutter in the whole library, but in an album
        // someone put them there.
        skipsScreenshots = album == nil
    }

    /// The next photo, or nil if there are none (or none that will load).
    func next() async -> CGImage? {
        switch choice.place {
        case .iPhone: return await nextOnIPhone()
        case .jellyfin: return await nextOnJellyfin()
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
                if ids.isEmpty { ids = try await account.service.jellyfinRandom(login, album: choice.jellyfinAlbum) }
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

    private func nextOnIPhone() async -> CGImage? {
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
