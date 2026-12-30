import Foundation

/// An sRGB colour with components 0…1.
public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public var luminance: Double {
        func ch(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)
    }
    public var saturation: Double { let mx = max(r, g, b), mn = min(r, g, b); return mx == 0 ? 0 : (mx - mn) / mx }
    public func mixed(with o: RGB, _ t: Double) -> RGB { RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
    func distance(_ o: RGB) -> Double { let dr = r - o.r, dg = g - o.g, db = b - o.b; return dr * dr + dg * dg + db * db }
}

/// The colours a background is painted with, taken from a song's artwork.
public struct ArtworkPalette: Codable, Equatable, Sendable {
    /// Most characteristic colour (saturated and common), then supporting colours, darkest last.
    public var primary: RGB, secondary: RGB, tertiary: RGB
    /// A dark shade of the primary colour, so white text stays readable on top of it.
    public var deep: RGB
    /// The colour of the whole picture taken together.
    public var average: RGB?
    public init(primary: RGB, secondary: RGB, tertiary: RGB, deep: RGB, average: RGB? = nil) {
        self.primary = primary; self.secondary = secondary; self.tertiary = tertiary; self.deep = deep; self.average = average
    }

    /// The two ends of the player's page: the average colour, dark enough for white text on any artwork and never black.
    public var page: (top: RGB, bottom: RGB) {
        let a: RGB = average ?? primary
        let bright: Double = max(a.r, a.g, a.b)
        let top: Double = min(0.40, max(0.20, bright * 0.62))
        let k: Double = bright > 0.02 ? top / bright : 0
        let t: RGB = k > 0 ? RGB(a.r * k, a.g * k, a.b * k) : RGB(top, top, top)
        return (t, RGB(t.r * 0.56, t.g * 0.56, t.b * 0.56))
    }

    /// Used when a song has no artwork: calm and theme-neutral.
    public static let fallback = ArtworkPalette(primary: RGB(0.25, 0.27, 0.36), secondary: RGB(0.16, 0.17, 0.24), tertiary: RGB(0.10, 0.10, 0.15), deep: RGB(0.05, 0.05, 0.08))

    /// Extracts a palette from RGBA pixels (any size; a small thumbnail is plenty). Deterministic:
    /// a fixed k-means seeded from a colour histogram, so the same artwork always gives the same palette.
    public static func extract(rgba: [UInt8], k: Int = 4) -> ArtworkPalette {
        var px: [RGB] = []
        px.reserveCapacity(rgba.count / 4)
        var i = 0
        while i + 3 < rgba.count {
            if rgba[i + 3] > 32 { px.append(RGB(Double(rgba[i]) / 255, Double(rgba[i + 1]) / 255, Double(rgba[i + 2]) / 255)) }
            i += 4
        }
        guard !px.isEmpty else { return .fallback }
        // seeds: the most populated cells of a 4×4×4 histogram
        var cells: [Int: (Int, RGB)] = [:]
        for p in px {
            let key = min(3, Int(p.r * 4)) << 4 | min(3, Int(p.g * 4)) << 2 | min(3, Int(p.b * 4))
            let e = cells[key] ?? (0, RGB(0, 0, 0))
            cells[key] = (e.0 + 1, RGB(e.1.r + p.r, e.1.g + p.g, e.1.b + p.b))
        }
        var centres = cells.sorted { $0.value.0 != $1.value.0 ? $0.value.0 > $1.value.0 : $0.key < $1.key }.prefix(k)
            .map { RGB($0.value.1.r / Double($0.value.0), $0.value.1.g / Double($0.value.0), $0.value.1.b / Double($0.value.0)) }
        var counts = [Int](repeating: 0, count: centres.count)
        for _ in 0..<6 {
            var sums = [RGB](repeating: RGB(0, 0, 0), count: centres.count)
            counts = [Int](repeating: 0, count: centres.count)
            for p in px {
                var best = 0, bd = Double.infinity
                for (j, c) in centres.enumerated() { let d = p.distance(c); if d < bd { bd = d; best = j } }
                sums[best] = RGB(sums[best].r + p.r, sums[best].g + p.g, sums[best].b + p.b); counts[best] += 1
            }
            for j in centres.indices where counts[j] > 0 { centres[j] = RGB(sums[j].r / Double(counts[j]), sums[j].g / Double(counts[j]), sums[j].b / Double(counts[j])) }
        }
        let total = Double(px.count)
        // rank: share of the picture, boosted by saturation (a small vivid area beats a large grey one)
        let ranked = centres.indices.filter { counts[$0] > 0 }
            .sorted { a, b in
                let sa = Double(counts[a]) / total * (0.35 + centres[a].saturation), sb = Double(counts[b]) / total * (0.35 + centres[b].saturation)
                return sa != sb ? sa > sb : a < b
            }
            .map { centres[$0] }
        let primary = ranked[0]
        let secondary = ranked.count > 1 ? ranked[1] : primary.mixed(with: RGB(0, 0, 0), 0.35)
        let tertiary = ranked.count > 2 ? ranked[2] : secondary.mixed(with: RGB(0, 0, 0), 0.35)
        var all = RGB(0, 0, 0)
        for p in px { all = RGB(all.r + p.r, all.g + p.g, all.b + p.b) }
        let average = RGB(all.r / total, all.g / total, all.b / total)
        return ArtworkPalette(primary: primary, secondary: secondary, tertiary: tertiary, deep: darkened(primary, toLuminance: 0.03), average: average)
    }

    /// Mixes `c` toward black until its luminance is at most `target`.
    public static func darkened(_ c: RGB, toLuminance target: Double) -> RGB {
        var t = 0.0, out = c
        while out.luminance > target && t < 1 { t += 0.05; out = c.mixed(with: RGB(0, 0, 0), t) }
        return out
    }
}

/// Star positions for the Cosmic theme, generated once from a seed (no per-frame randomness, so the
/// sky is identical every time and costs nothing to recompute).
public struct Starfield: Equatable, Sendable {
    public struct Star: Equatable, Sendable {
        /// Position 0…1 in both axes; `depth` 0 (far, small, slow) … 1 (near, larger, faster).
        public var x: Double, y: Double, depth: Double, twinklePhase: Double
    }
    public let stars: [Star]

    public init(count: Int, seed: UInt64) {
        var state = seed &+ 0x9E3779B97F4A7C15
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        stars = (0..<max(0, count)).map { _ in Star(x: next(), y: next(), depth: pow(next(), 2), twinklePhase: next() * 2 * .pi) }
    }

    /// Where a star is after `time` seconds of drift (wraps around; `speed` in screen fractions per second for the nearest stars).
    public static func position(_ s: Star, time: Double, speed: Double = 0.004) -> (x: Double, y: Double) {
        let dx = time * speed * (0.2 + s.depth)
        var x = (s.x - dx).truncatingRemainder(dividingBy: 1)
        if x < 0 { x += 1 }
        return (x, s.y)
    }

    /// Brightness 0…1 at `time` (a slow twinkle; constant when `animated` is false).
    public static func brightness(_ s: Star, time: Double, animated: Bool) -> Double {
        let base = 0.35 + 0.65 * s.depth
        guard animated else { return base }
        return base * (0.75 + 0.25 * sin(time * (0.6 + s.depth) + s.twinklePhase))
    }
}
