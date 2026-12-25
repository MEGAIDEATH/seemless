import Foundation
import ImageIO
import UIKit
import SwiftUI
import SeemlessCore

/// Artwork files (one per song, as imported or edited) decoded at the size they are shown:
/// thumbnails are made with ImageIO on a background queue and kept in a memory-bounded cache, so a
/// grid of hundreds of albums never decodes full-resolution images, and never on the main thread.
final class ArtworkStore: @unchecked Sendable {
    let directory: URL
    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "Seemless artwork", qos: .userInitiated, attributes: .concurrent)
    /// Changes whenever an artwork file is replaced, so views reload it.
    private(set) var revisions: [UUID: Int] = [:]
    private let lock = NSLock()
    private var palette: [UUID: UIColor] = [:]

    init(directory: URL) {
        self.directory = directory
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func url(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).img") }
    private func key(_ id: UUID, _ px: Int) -> NSString { "\(id.uuidString)#\(px)#\(revision(id))" as NSString }
    func revision(_ id: UUID) -> Int { lock.lock(); defer { lock.unlock() }; return revisions[id] ?? 0 }

    func invalidate(_ id: UUID) {
        lock.lock(); revisions[id, default: 0] += 1; palette[id] = nil; lock.unlock()
    }

    func invalidateAll() {
        lock.lock(); for k in revisions.keys { revisions[k, default: 0] += 1 }; palette.removeAll(); lock.unlock()
        cache.removeAllObjects()
    }

    func cached(_ id: UUID, maxPixel: Int) -> UIImage? { cache.object(forKey: key(id, maxPixel)) }

    /// Synchronous (cached) decode, for the lock screen and Now Playing.
    func imageNow(_ id: UUID, maxPixel: Int) -> UIImage? {
        if let c = cached(id, maxPixel: maxPixel) { return c }
        guard let img = Self.decode(url(id), maxPixel: maxPixel) else { return nil }
        cache.setObject(img, forKey: key(id, maxPixel), cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    func load(_ id: UUID, maxPixel: Int, done: @escaping (UIImage?) -> Void) {
        if let c = cached(id, maxPixel: maxPixel) { done(c); return }
        let k = key(id, maxPixel), u = url(id)
        queue.async { [weak self] in
            let img = Self.decode(u, maxPixel: maxPixel)
            if let img, let self { self.cache.setObject(img, forKey: k, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4)) }
            DispatchQueue.main.async { done(img) }
        }
    }

    static func decode(_ url: URL, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// The representative colour of a song's artwork (for artwork-derived accents), computed once.
    func accent(_ id: UUID) -> UIColor? {
        lock.lock(); if let c = palette[id] { lock.unlock(); return c }; lock.unlock()
        guard let img = Self.decode(url(id), maxPixel: 64), let c = AccentExtraction.representative(img) else { return nil }
        lock.lock(); palette[id] = c; lock.unlock()
        return c
    }
}

/// Song artwork at a given size, loaded asynchronously; a neutral placeholder only when the song has none.
struct ArtworkImage: View {
    @EnvironmentObject var library: LibraryModel
    @ObservedObject var themeObserver = ThemeState.shared
    let trackId: UUID?
    var size: CGFloat? = nil
    var corner: CGFloat = 6
    @State private var image: UIImage?
    @State private var loadedKey: String?
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            let side = size ?? geo.size.width
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(Theme.surface.opacity(2))
                    Image(systemName: "music.note").font(.system(size: max(12, side * 0.3))).foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .onAppear { load(side) }
            .onChange(of: trackId) { _ in load(side) }
            .onChange(of: library.artworkRevision) { _ in load(side) }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func load(_ side: CGFloat) {
        guard let id = trackId, library.track(id)?.hasArtwork == true else { image = nil; loadedKey = nil; return }
        let px = Self.bucket(Int(side * scale))
        let k = "\(id)#\(px)#\(library.artworkStore.revision(id))"
        if k == loadedKey { return }
        if let c = library.artworkStore.cached(id, maxPixel: px) { image = c; loadedKey = k; return }
        library.artworkStore.load(id, maxPixel: px) { img in
            guard id == trackId else { return }
            image = img; loadedKey = k
        }
    }

    /// A few fixed sizes, so the cache is shared between screens.
    static func bucket(_ px: Int) -> Int { [96, 192, 384, 768, 1200].first { $0 >= px } ?? 1200 }
}

/// Picks a representative, vivid colour from artwork and makes it readable.
enum AccentExtraction {
    /// Weighted average of saturated, mid-bright pixels; falls back to the overall average.
    static func representative(_ image: UIImage) -> UIColor? {
        let n = 32
        guard let cg = image.cgImage, let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var acc = (0.0, 0.0, 0.0, 0.0), all = (0.0, 0.0, 0.0)
        for i in 0..<(n * n) {
            let r = Double(p[i * 4]) / 255, g = Double(p[i * 4 + 1]) / 255, b = Double(p[i * 4 + 2]) / 255
            all.0 += r; all.1 += g; all.2 += b
            let mx = max(r, g, b), mn = min(r, g, b), sat = mx == 0 ? 0 : (mx - mn) / mx
            let w = sat * sat * (1 - abs(mx - 0.65) * 1.2)
            if w > 0.05 { acc.0 += r * w; acc.1 += g * w; acc.2 += b * w; acc.3 += w }
        }
        let count = Double(n * n)
        let c = acc.3 > 0.5 ? (acc.0 / acc.3, acc.1 / acc.3, acc.2 / acc.3) : (all.0 / count, all.1 / count, all.2 / count)
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    }

    /// Adjusts lightness until the colour has at least 3:1 contrast with the background (WCAG for UI
    /// components and large text), keeping its hue.
    static func readable(_ c: UIColor, on background: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let bgLum = luminance(background)
        var best = c
        for step in 0...20 {
            let delta = CGFloat(step) * 0.04
            let lighter = UIColor(hue: h, saturation: max(0.35, s), brightness: min(1, b + delta), alpha: 1)
            let darker = UIColor(hue: h, saturation: max(0.35, s), brightness: max(0.15, b - delta), alpha: 1)
            let candidate = bgLum < 0.4 ? lighter : darker
            best = candidate
            if contrast(luminance(candidate), bgLum) >= 3 { return candidate }
        }
        return best
    }

    /// Black or white text on top of the colour, whichever reads better.
    static func foreground(on c: UIColor) -> UIColor { contrast(luminance(c), 1) > contrast(luminance(c), 0) ? .white : .black }

    static func luminance(_ c: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func ch(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)
    }
    static func contrast(_ l1: Double, _ l2: Double) -> Double { (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05) }
}
