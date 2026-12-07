import SwiftUI
import ImageIO
import UIKit
import LumenCore

/// Memory-safe remote image. Decodes at display size with ImageIO (a 24 MP press photo decoded at
/// full size is ~96 MB and gets the app killed on real devices - Breef lesson #5), caches decoded
/// thumbnails in memory and responses on disk, and respects Low Data Mode.
struct DownsampledImage: View {
    let url: URL
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Rectangle().fill(Theme.hairline)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        .transition(.opacity)
                } else if failed {
                    Image(systemName: "photo").foregroundStyle(Theme.inkTertiary)
                }
            }
            .task(id: url) {
                let maxPixel = max(proxy.size.width, proxy.size.height) * scale
                if let img = await ImageLoader.shared.load(url, maxPixel: max(maxPixel, 300)) {
                    withAnimation(.easeOut(duration: 0.2)) { image = img }
                } else { failed = true }
            }
        }
        .accessibilityHidden(true)       // headlines carry the meaning; publisher alt text is rarely present in feeds
    }
}

actor ImageLoader {
    static let shared = ImageLoader()
    private let memory = NSCache<NSURL, UIImage>()
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 150 << 20)
        config.allowsConstrainedNetworkAccess = false      // Low Data Mode: no photos
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
        memory.totalCostLimit = 60 << 20
    }

    /// Hosts that failed recently are skipped for a while instead of re-requested by every card.
    private var failedHosts: [String: Date] = [:]

    func purge() {
        memory.removeAllObjects()
        failedHosts = [:]
    }

    func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = url as NSURL
        // A cached copy is reused only if it's big enough for this request (a prefetched phone-width
        // photo must not be stretched across an unfolded iPhone Duo).
        if let hit = memory.object(forKey: key), max(hit.size.width, hit.size.height) * hit.scale >= min(maxPixel, 2_400) * 0.8 { return hit }
        let perf = Perf.begin("image")
        defer { Perf.end(perf) }
        // Image URLs come from feeds: https only, never local files or other schemes.
        guard let safe = LinkSafety.upgraded(url), let host = safe.host else { return nil }
        if let until = failedHosts[host], until > Date() { return nil }
        // Bound the decode size: never ask ImageIO for more than ~2,400 px (a full-width Duo image).
        let pixels = min(max(maxPixel, 100), 2_400)
        guard let result = try? await session.data(from: safe) else {
            failedHosts[host] = Date().addingTimeInterval(300)
            return nil
        }
        let (data, response) = result
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              data.count < 25 << 20 else { return nil }   // ImageIO below rejects anything that isn't an image
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        memory.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
        return img
    }
}
