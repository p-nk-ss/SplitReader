import Foundation
import MirrolitData
import UIKit

/// The catalog rows' cover pictures, fetched through the catalog's one transport (its User-Agent
/// and pinned Accept-Language) and kept in memory. A row asks only while it is on screen. A failure
/// (the network, a body that is not a picture, a cancelled fetch) is nil, is not remembered — the
/// next ask fetches again — and is not logged.
@MainActor
final class CatalogCovers {
    static let cacheLimit = 200

    private let transport: any CatalogTransport
    private let cache = NSCache<NSURL, UIImage>()

    init(transport: any CatalogTransport) {
        self.transport = transport
        cache.countLimit = Self.cacheLimit
    }

    func image(_ url: URL) async -> UIImage? {
        if let kept = cache.object(forKey: url as NSURL) { return kept }
        guard let data = try? await transport.get(url), let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
