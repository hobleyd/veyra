import UIKit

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
