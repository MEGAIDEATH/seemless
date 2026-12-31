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

    /// iOS is short of memory: decoded pictures go (they are decoded again when shown).
    func releaseMemory() { cache.removeAllObjects() }

    func cached(_ id: UUID, maxPixel: Int) -> UIImage? { cache.object(forKey: key(id, maxPixel)) }

    /// Decodes in the background. Cancelling the returned flag skips the work if it has not begun (songs
    /// skipped quickly, cells scrolled past); `done` is not called then.
    @discardableResult
    func load(_ id: UUID, maxPixel: Int, done: @escaping (UIImage?) -> Void) -> CancellationFlag {
        let flag = CancellationFlag()
        if let c = cached(id, maxPixel: maxPixel) { done(c); return flag }
        let k = key(id, maxPixel), u = url(id)
        queue.async { [weak self] in
            if flag.isCancelled { return }
            let img = Self.decode(u, maxPixel: maxPixel)
            if img == nil { Diagnostics.shared.log.record(.artwork, "artwork could not be read", track: id) }
            if let img, let self { self.cache.setObject(img, forKey: k, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4)) }
            DispatchQueue.main.async { if !flag.isCancelled { done(img) } }
        }
        return flag
    }

    static func decode(_ url: URL, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Frames of an animated artwork file (GIF, animated WebP/PNG/HEICS, as far as ImageIO decodes them),
    /// or nil for a still image. Decoded so that all frames together fit `AnimationBudget`: a long
    /// animation gets smaller frames instead of using unbounded memory. Verified by tests with real GIF and animated WebP files.
    struct Animation { let frames: [UIImage]; let duration: Double }

    static func animation(_ src: CGImageSource, maxPixel: Int) -> Animation? {
        let count = CGImageSourceGetCount(src)
        guard count > 1 else { return nil }
        let plan = AnimationBudget.plan(frames: count, maxPixel: maxPixel)
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: plan.pixel]
        var frames: [UIImage] = [], total = 0.0
        for i in 0..<plan.frames {
            autoreleasepool {
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) else { return }
                frames.append(UIImage(cgImage: cg)); total += frameDelay(src, i)
            }
        }
        return frames.count > 1 ? Animation(frames: frames, duration: max(total, 0.1)) : nil
    }

    static func animation(data: Data, maxPixel: Int) -> Animation? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { animation($0, maxPixel: maxPixel) }
    }

    func animation(_ id: UUID, maxPixel: Int) -> Animation? {
        CGImageSourceCreateWithURL(url(id) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap { Self.animation($0, maxPixel: maxPixel) }
    }

    static func frameDelay(_ src: CGImageSource, _ i: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] ?? [:]
        let containers: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (dict, unclamped, clamped) in containers {
            if let d = props[dict] as? [CFString: Any] {
                let v = (d[unclamped] as? Double) ?? (d[clamped] as? Double) ?? 0
                return v < 0.02 ? 0.1 : v
            }
        }
        return 0.1
    }

    /// The representative colour of a song's artwork (for artwork-derived accents), computed once.
    func accent(_ id: UUID) -> UIColor? {
        lock.lock(); if let c = palette[id] { lock.unlock(); return c }; lock.unlock()
        guard let img = Self.decode(url(id), maxPixel: 64), let c = AccentExtraction.representative(img) else { return nil }
        lock.lock(); palette[id] = c; lock.unlock()
        return c
    }
}

/// Keeps one view's artwork request current. Every request gets a new generation; a completion that
/// arrives for an older request is dropped. (The previous view compared the finished track id with a
/// copy of itself, so after A → B a slow load of A could finish last and put A's artwork on B.)
final class ArtworkLoader: ObservableObject {
    typealias Fetch = (_ id: UUID, _ px: Int, _ done: @escaping (UIImage?) -> Void) -> Void
    @Published private(set) var image: UIImage?
    /// The track whose artwork `image` is (nil while nothing, or the placeholder, is shown).
    @Published private(set) var shownTrackId: UUID?
    private(set) var key: String?
    private var generation = 0
    /// Stops the load that is under way (set by `fetch`).
    var cancelFetch: (() -> Void)?
    /// A picture arrived from the background (not called for one found in memory).
    var onLoaded: (() -> Void)?

    /// The next request loads again even if nothing changed.
    func forget() { key = nil }

    /// `cached` answers at once from memory; `fetch` loads in the background.
    func request(trackId: UUID?, hasArtwork: Bool, px: Int, revision: Int, cached: (UUID, Int) -> UIImage?, fetch: Fetch) {
        let k = trackId.map { "\($0)#\(px)#\(revision)#\(hasArtwork)" }
        if k == key { return }
        key = k
        generation += 1
        cancelFetch?(); cancelFetch = nil
        let gen = generation
        guard let id = trackId, hasArtwork else { image = nil; shownTrackId = nil; return }
        if let c = cached(id, px) { image = c; shownTrackId = id; return }
        // never keep showing the previous song's artwork while the new one loads
        if shownTrackId != id { image = nil; shownTrackId = nil }
        fetch(id, px) { [weak self] img in
            guard let self, gen == self.generation else { return }
            self.cancelFetch = nil
            self.image = img; self.shownTrackId = img == nil ? nil : id
            self.onLoaded?()
        }
    }
}

/// Song artwork at a given size, loaded asynchronously; a neutral placeholder only when the song has none.
struct ArtworkImage: View {
    @EnvironmentObject var library: LibraryModel
    @ObservedObject var themeObserver = ThemeState.shared
    /// A song, or the id of a picture chosen for a playlist.
    let trackId: UUID?
    var size: CGFloat? = nil
    var corner: CGFloat = 6
    /// When set, the artwork is announced ("Artwork for …" / "No artwork for …") instead of hidden.
    var accessibilityTitle: String? = nil
    @StateObject private var loader = ArtworkLoader()
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            let side = size ?? geo.size.width
            ZStack {
                ArtworkPicture(image: loader.shownTrackId == trackId ? loader.image : nil, side: side)
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            // the song is passed on explicitly: an `onChange` closure may still see the view's previous values
            .onAppear { load(trackId, side) }
            .onChange(of: trackId) { id in load(id, side) }
            .onChange(of: library.artworkRevision) { _ in load(trackId, side) }
            .onChange(of: trackId.map { library.hasPicture($0) }) { _ in load(trackId, side) }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: size, height: size)
        .modifier(ArtworkAccessibility(title: accessibilityTitle, shown: loader.image != nil && loader.shownTrackId == trackId))
    }

    private func load(_ trackId: UUID?, _ side: CGFloat) {
        let store = library.artworkStore, loader = self.loader
        let has = trackId.map { library.hasPicture($0) } ?? false
        loader.request(trackId: trackId, hasArtwork: has, px: Self.bucket(Int(side * scale)),
                       revision: trackId.map { store.revision($0) } ?? 0,
                       cached: { store.cached($0, maxPixel: $1) },
                       fetch: { id, px, done in
                           let flag = store.load(id, maxPixel: px, done: done)
                           loader.cancelFetch = { flag.cancel() }
                       })
    }

    /// A few fixed sizes, so the cache is shared between screens.
    static func bucket(_ px: Int) -> Int { [96, 192, 384, 768, 1200].first { $0 >= px } ?? 1200 }
}

/// A picture, or the neutral placeholder.
struct ArtworkPicture: View {
    let image: UIImage?
    let side: CGFloat
    /// In the player the cover lies on black, whatever the theme.
    var onBlack = false
    var body: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            ZStack {
                Rectangle().fill(onBlack ? Color.white.opacity(0.16) : Theme.surface.opacity(2))
                Image(systemName: "music.note").font(.system(size: max(12, side * 0.3))).foregroundStyle(onBlack ? Color.white.opacity(0.55) : Theme.secondaryText)
            }
        }
    }
}

/// The playing song's artwork, from the player itself: the mini-player and Now Playing always agree.
struct CurrentArtwork: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var loader: ArtworkLoader
    let track: Track
    let size: CGFloat
    var corner: CGFloat = 6
    var onBlack = false

    var body: some View {
        let image = loader.shownTrackId == track.id ? loader.image : nil
        ArtworkPicture(image: image, side: size, onBlack: onBlack)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .modifier(ArtworkAccessibility(title: track.title, shown: image != nil))
    }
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

    /// The colour as the background of a page of text: dark or pale, as the theme is, keeping its hue.
    static func page(_ c: UIColor, dark: Bool) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return dark ? UIColor(hue: h, saturation: min(s, 0.75), brightness: 0.24, alpha: 1) : UIColor(hue: h, saturation: min(s * 0.35, 0.22), brightness: 0.95, alpha: 1)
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

private struct ArtworkAccessibility: ViewModifier {
    let title: String?
    let shown: Bool
    func body(content: Content) -> some View {
        if let title {
            content.accessibilityElement()
                .accessibilityLabel(shown ? "Artwork for \(title)" : "No artwork for \(title)")
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("artwork")
        } else {
            content.accessibilityHidden(true)
        }
    }
}
