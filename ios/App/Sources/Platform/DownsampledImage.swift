import SwiftUI
import ImageIO
import UIKit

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

    func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = url as NSURL
        if let hit = memory.object(forKey: key) { return hit }
        guard let result = try? await session.data(from: url) else { return nil }
        let (data, response) = result
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              data.count < 25 << 20 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        memory.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
        return img
    }
}
