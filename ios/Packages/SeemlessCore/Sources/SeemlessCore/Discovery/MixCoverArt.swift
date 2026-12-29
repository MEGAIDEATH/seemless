import Foundation

/// The picture behind a mix's name, worked out point by point: flowing silk for the moods, a glowing ring for every
/// Rotation, bands with a sun, moon, blossom or leaf for the seasons. No image files, nothing copied; the same mix
/// always looks the same.
public enum MixCoverArt {
    public struct RGB: Equatable, Sendable {
        public var r, g, b: Double
        public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        init(_ hex: Int) { self.init(Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255) }
        /// hue 0…1
        init(hue: Double, _ s: Double, _ v: Double) {
            func c(_ n: Double) -> Double { let k = (n + hue * 6).truncatingRemainder(dividingBy: 6); return v - v * s * max(0, min(k, 4 - k, 1)) }
            self.init(c(5), c(3), c(1))
        }
        func to(_ o: RGB, _ t: Double) -> RGB { let t = min(max(t, 0), 1); return RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
    }
    public enum Look: Equatable, Sendable {
        /// ground, two sheets, and the light on their folds
        case silk(RGB, RGB, RGB, RGB)
        case ring(hue: Double)
        case season(SeemlessMix.Season)
    }

    public static func look(_ id: String) -> Look {
        if id == SeemlessMix.rotation { return .ring(hue: 0.115) }
        if let m = SeemlessMix(rawValue: id) {
            switch m {
            case .favorites: return .silk(RGB(0x4A1BE0), RGB(0x9A2BF2), RGB(0xF07F9C), RGB(0x5B2F8F))
            case .chill: return .silk(RGB(0x23549E), RGB(0x46C4D2), RGB(0x55CC4E), RGB(0x2F9FC0))
            case .newMusic: return .silk(RGB(0xF2757A), RGB(0xF4B3CC), RGB(0xEE3550), RGB(0xF7C9C0))
            case .energy: return .silk(RGB(0xE8331F), RGB(0xFF9A1F), RGB(0xFFD84A), RGB(0xC2185B))
            case .lateNight: return .silk(RGB(0x0B1238), RGB(0x3A2C8C), RGB(0x1FA3B8), RGB(0x141A52))
            case .winter: return .season(.winter)
            case .spring: return .season(.spring)
            case .summer: return .season(.summer)
            case .fall: return .season(.fall)
            }
        }
        let h = hash(id)
        if id == SeemlessMix.fastRotation { return .ring(hue: 0.985) }
        if id == SeemlessMix.slowRotation { return .ring(hue: 0.6) }
        // the colours of the wheel without the yellow that Rotation itself has
        if id.hasPrefix(SeemlessMix.rotation) { return .ring(hue: 0.28 + 0.64 * Double(h % 997) / 997) }
        let a = Double(h % 997) / 997
        return .silk(RGB(hue: a, 0.75, 0.72), RGB(hue: a + 0.1, 0.6, 0.9), RGB(hue: a + 0.45, 0.55, 0.95), RGB(hue: a + 0.93, 0.7, 0.55))
    }

    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h ^ (h >> 31)
    }

    /// `size` × `size` points, four bytes each (red, green, blue, 255).
    public static func render(_ id: String, size: Int) -> [UInt8] {
        let look = look(id), h = hash(id), n = max(size, 1)
        // a different piece of the same cloth for every mix
        let p = (Double(h % 1009) / 1009 * 6.28, Double(h / 1009 % 1009) / 1009 * 6.28), px = 1 / Double(n)
        var out = [UInt8](repeating: 255, count: n * n * 4)
        for j in 0..<n {
            for i in 0..<n {
                let x = (Double(i) + 0.5) * px, y = (Double(j) + 0.5) * px
                let c: RGB
                switch look {
                case .silk(let a, let b, let d, let e): c = silk(x, y, p, a, b, d, e)
                case .ring(let hue): c = ring(x, y, p, hue)
                case .season(let s): c = season(x, y, px, s)
                }
                let k = 4 * (j * n + i)
                out[k] = UInt8(min(max(c.r, 0), 1) * 255); out[k + 1] = UInt8(min(max(c.g, 0), 1) * 255); out[k + 2] = UInt8(min(max(c.b, 0), 1) * 255)
            }
        }
        return out
    }

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }

    /// Two sheets of cloth over a ground. A sheet has one crisp edge (the fold) and fades away on its other side.
    private static func silk(_ x: Double, _ y: Double, _ p: (Double, Double), _ ground: RGB, _ one: RGB, _ two: RGB, _ dark: RGB) -> RGB {
        let u = x + 0.13 * sin(3.1 * y + p.0) + 0.05 * sin(6.3 * x + 2 * y + p.1), v = y + 0.12 * sin(2.7 * x + p.1) + 0.05 * sin(5.1 * y - 3 * x + p.0)
        var c = ground.to(dark, smooth(0.35, 1.25, 0.55 * u + 0.75 * v))
        // the wide one rises from below
        let f = v - 0.62 + 0.22 * sin(2.6 * u + p.0 * 0.5)
        c = c.to(one, smooth(-0.10, 0.22, f) * (1 - 0.55 * smooth(0.25, 0.75, f)))
        // the narrow one crosses it from the upper right
        let g = u - 0.60 + 0.30 * sin(2.9 * v + p.1 * 0.4)
        let edge = smooth(-0.012 - 0.12 * smooth(0.35, 0.95, v), 0.02, g)
        c = c.to(two, edge * (1 - smooth(0.05, 0.42, g)) * (1 - 0.65 * smooth(0.55, 1.0, v)))
        // light along the fold, shade before it
        c = c.to(RGB(1, 1, 1), 0.16 * exp(-pow((g - 0.05) / 0.045, 2)) * (1 - smooth(0.4, 0.8, v)))
        c = c.to(dark, 0.28 * exp(-pow((g + 0.09) / 0.08, 2)) * (1 - smooth(0.6, 1, v)))
        return c
    }

    /// Part of a large glowing ring: Rotation.
    private static func ring(_ x: Double, _ y: Double, _ p: (Double, Double), _ hue: Double) -> RGB {
        let ground = RGB(hue: hue - 0.035, 0.96, 0.86), deep = RGB(hue: hue - 0.06, 1, 0.62), light = RGB(hue: hue + 0.03, 0.72, 1), glow = RGB(hue: hue + 0.05, 0.28, 1)
        let cx = 0.30 + 0.18 * sin(p.0), cy = 0.72 + 0.16 * sin(p.1), dx = x - cx, dy = y - cy, r = (dx * dx + dy * dy).squareRoot(), a = atan2(dy, dx)
        var c = ground.to(deep, smooth(0.3, 1.2, 0.8 * x + 0.5 * (1 - y)))
        let outer = 0.60, inner = 0.22, t = (r - inner) / (outer - inner)
        // the body turns from light to shade around the circle
        let turn = 0.5 + 0.5 * cos(a + 0.9 + p.0 * 0.3)
        let body = light.to(glow, turn * smooth(0.0, 0.6, t) * (1 - smooth(0.62, 1, t))).to(ground, 0.75 * (1 - turn))
        let cover = smooth(-0.05, 0.22, t) * (1 - smooth(0.985, 1.0, t))
        c = c.to(deep, 0.35 * smooth(1.0, 1.02, t) * (1 - smooth(1.02, 1.5, t)))
        c = c.to(body, cover)
        c = c.to(glow, 0.55 * cover * exp(-pow((t - 0.93) / 0.05, 2)) * turn)
        return c
    }

    /// Flat bands that swell from one corner, and the season's sign.
    private static func season(_ x: Double, _ y: Double, _ px: Double, _ s: SeemlessMix.Season) -> RGB {
        let from: RGB, to: RGB, mid: RGB, sign: RGB
        switch s {
        case .summer: (from, mid, to, sign) = (RGB(0xFDB92B), RGB(0xF97324), RGB(0xF5341A), RGB(0xFFC92F))
        case .winter: (from, mid, to, sign) = (RGB(0xD5EEFA), RGB(0x5FA8DB), RGB(0x173A7A), RGB(0xF4FBFF))
        case .spring: (from, mid, to, sign) = (RGB(0xF9C6DA), RGB(0x8FD08A), RGB(0x1E8F6B), RGB(0xFFE3EE))
        case .fall: (from, mid, to, sign) = (RGB(0xE9A23B), RGB(0xB5482A), RGB(0x54202B), RGB(0xF2B441))
        }
        // how far along the diagonal, in bands with a wave in their edges
        func band(_ x: Double, _ y: Double) -> Double { (x + (1 - y)) * 0.5 + 0.034 * sin((x - (1 - y)) * 8.5 + 0.6) }
        let steps = 10.0, d = band(x, y) * steps, k = d.rounded(.down), e = min((d - k) / (px * steps), 1)
        func tone(_ k: Double) -> RGB { let t = min(max(k / (steps - 1), 0), 1); return t < 0.5 ? from.to(mid, t * 2) : mid.to(to, t * 2 - 1) }
        var c = tone(k - 1).to(tone(k), e)
        func cover(_ d: Double) -> Double { min(max(0.5 - d / px, 0), 1) }
        let dx = x - 0.575, dy = y - 0.42, r = (dx * dx + dy * dy).squareRoot(), a = atan2(dy, dx)
        switch s {
        case .summer:
            // the sun goes down behind the wave
            c = c.to(sign, cover(r - 0.285) * min(max((d - 4.55) / (px * steps) + 0.5, 0), 1))
        case .winter:
            // the moon, thinned by a second circle, and falling snow
            let r2 = ((dx + 0.11) * (dx + 0.11) + (dy + 0.05) * (dy + 0.05)).squareRoot()
            c = c.to(sign, cover(max(r - 0.25, 0.235 - r2)))
            for q in 0..<34 {
                let h = hash("snow\(q)"), sx = Double(h % 1000) / 1000, sy = Double(h / 1000 % 1000) / 1000, sr = 0.004 + 0.008 * Double(h / 1_000_000 % 100) / 100
                let f = ((x - sx) * (x - sx) + (y - sy) * (y - sy)).squareRoot()
                c = c.to(RGB(1, 1, 1), 0.85 * cover(f - sr))
            }
        case .spring:
            // a blossom of five petals
            func petals(_ size: Double, _ turn: Double) -> Double { r - size * (0.62 + 0.38 * pow(abs(cos(2.5 * (a + turn))), 0.7)) }
            c = c.to(sign, cover(petals(0.30, 0.3)))
            c = c.to(RGB(0xF48FB4), cover(petals(0.17, 0.3)))
            c = c.to(RGB(0xFFD54F), cover(r - 0.05))
        case .fall:
            // a leaf on its stalk: two arcs that meet in a point, and its veins
            let q = 0.72, lx = dx * cos(q) - dy * sin(q), ly = dx * sin(q) + dy * cos(q)
            let leaf = max(((lx - 0.17) * (lx - 0.17) + ly * ly).squareRoot(), ((lx + 0.17) * (lx + 0.17) + ly * ly).squareRoot()) - 0.33
            c = c.to(sign, cover(leaf))
            c = c.to(mid, 0.8 * cover(abs(lx) - 0.006) * cover(max(-0.27 - ly, ly - 0.42)))
            let vein = abs(((ly + abs(lx) * 0.75) * 11).truncatingRemainder(dividingBy: 1) - (ly + abs(lx) * 0.75 < 0 ? -0.5 : 0.5)) / 11
            c = c.to(mid, 0.55 * cover(vein - 0.003) * cover(leaf + 0.03))
        }
        return c
    }
}
