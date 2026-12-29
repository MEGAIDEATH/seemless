import UIKit
import SwiftUI
import SeemlessCore

/// Pictures from the catalogue, kept on disk (up to 200 MB, by the system's own URL cache) and, decoded at the
/// size they are shown, in memory. Nothing from here becomes part of the library.
final class RemoteImages: @unchecked Sendable {
    static let shared = RemoteImages()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    init() {
        memory.countLimit = 240
        let c = URLSessionConfiguration.default
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Pictures", isDirectory: true)
        c.urlCache = URLCache(memoryCapacity: 4_000_000, diskCapacity: 200_000_000, directory: dir)
        c.requestCachePolicy = .returnCacheDataElseLoad   // an address always names the same picture
        c.timeoutIntervalForRequest = 20
        session = URLSession(configuration: c)
    }

    func releaseMemory() { memory.removeAllObjects() }
    func cached(_ url: URL, maxPixel: Int) -> UIImage? { memory.object(forKey: "\(maxPixel)|\(url.absoluteString)" as NSString) }

    func image(_ url: URL, maxPixel: Int) async -> UIImage? {
        if let c = cached(url, maxPixel: maxPixel) { return c }
        var req = URLRequest(url: url)
        // with Battery Saver only pictures that are on this iPhone already
        if BatterySaver.isOn { req.cachePolicy = .returnCacheDataDontLoad }
        guard url.scheme == "https", let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let img = await Task.detached(priority: .userInitiated) { Self.decode(data, maxPixel: maxPixel) }.value
        if let img { memory.setObject(img, forKey: "\(maxPixel)|\(url.absoluteString)" as NSString) }
        return img
    }

    private static func decode(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// A picture from an https address, filling its frame; a note or a person until it is there.
struct RemoteArtwork: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let url: String?
    let size: CGFloat
    var corner: CGFloat = 10
    var placeholder = "music.note"
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Rectangle().fill(Theme.surface.opacity(2)); Image(systemName: placeholder).font(.system(size: size * 0.3)).foregroundStyle(Theme.secondaryText) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let u = url.flatMap({ URL(string: $0.replacingOccurrences(of: "{w}", with: "600").replacingOccurrences(of: "{h}", with: "600")) }) else { image = nil; return }
            let px = Int(size * scale)
            if let c = RemoteImages.shared.cached(u, maxPixel: px) { image = c; return }
            image = nil
            image = await RemoteImages.shared.image(u, maxPixel: px)
        }
    }
}
