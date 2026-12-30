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
        // the colours of the wheel without yellow: Rotation itself has it, and white words are lost on it
        if id.hasPrefix(SeemlessMix.rotation) { return .ring(hue: 0.45 + 0.47 * Double(h % 997) / 997) }
        let a = 0.44 + 0.60 * Double(h % 997) / 997
        return .silk(RGB(hue: a, 0.75, 0.72), RGB(hue: a + 0.1, 0.6, 0.9), RGB(hue: a + 0.45, 0.55, 0.95), RGB(hue: a + 0.93, 0.7, 0.55))
    }

    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h ^ (h >> 31)
    }

    /// `size` × `size` points, four bytes each (red, green, blue, 255). `page`: for the top of the mix's page, where the
    /// name stands below the picture and not on it.
    public static func render(_ id: String, size: Int, page: Bool = false) -> [UInt8] {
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
                case .ring(let hue): c = ring(x, y, p, hue, page)
                case .season(let s): c = season(x, y, px, s)
                }
                let k = 4 * (j * n + i)
                out[k] = UInt8(min(max(c.r, 0), 1) * 255); out[k + 1] = UInt8(min(max(c.g, 0), 1) * 255); out[k + 2] = UInt8(min(max(c.b, 0), 1) * 255)
            }
        }
        return out
    }

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }

    /// Cloth in soft light: the name's corner stays calm, a wide fold swings around it on the right, and a second
    /// colour glows from below. Nothing ends hard at the picture's edge, so it never looks cut.
    private static func silk(_ x: Double, _ y: Double, _ p: (Double, Double), _ ground: RGB, _ one: RGB, _ two: RGB, _ dark: RGB) -> RGB {
        let u = x + 0.035 * sin(4.2 * y + p.0), v = y + 0.035 * sin(3.8 * x + p.1)
        var c = ground.to(dark, smooth(0.45, 1.45, 0.75 * u + 0.75 * v))
        func glow(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Double { exp(-(pow((u - cx) / rx, 2) + pow((v - cy) / ry, 2))) }
        // the fold: outside of a wide oval around the name, crisp on top and ever softer on its way down
        let ox = 0.26 + 0.05 * sin(p.0), oy = 0.27 + 0.05 * sin(p.1), dx = (u - ox) / 1.06, dy = (v - oy) / (0.94 + 0.06 * cos(p.0))
        let d = (dx * dx + dy * dy).squareRoot() - 0.53, a = atan2(dy, dx)
        let soft = 0.014 + 0.17 * smooth(-0.15, 1.35, a)
        let fold = smooth(-soft, soft, d) * (1 - smooth(0.06, 0.50, d)) * smooth(-1.75, -0.75, a) * (1 - smooth(1.0, 2.0, a))
        c = c.to(dark, 0.30 * exp(-pow((d + 0.10) / 0.09, 2)) * smooth(-1.2, -0.3, a) * (1 - smooth(0.6, 1.5, a)))
        // the second colour from below
        c = c.to(one, 0.95 * glow(0.24 + 0.10 * sin(p.1), 0.90, 0.44, 0.34))
        c = c.to(two, 0.94 * fold)
        c = c.to(RGB(1, 1, 1), 0.14 * fold * exp(-pow((d - 0.07) / 0.06, 2)))
        return c.to(one, 0.40 * glow(0.62, 0.84, 0.30, 0.20))
    }

    /// A glowing ring, all of it inside the picture: Rotation. On a cover it stands under and right of the name, on
    /// the mix's page (`page`) in the middle above the title.
    private static func ring(_ x: Double, _ y: Double, _ p: (Double, Double), _ hue: Double, _ page: Bool) -> RGB {
        let ground = RGB(hue: hue - 0.035, 0.96, 0.86), deep = RGB(hue: hue - 0.06, 1, 0.62), light = RGB(hue: hue + 0.03, 0.72, 1), glow = RGB(hue: hue + 0.05, 0.28, 1)
        let cx = page ? 0.5 : 0.65, cy = page ? 0.42 : 0.665, outer = page ? 0.29 : 0.29, inner = outer * 0.52
        let dx = x - cx, dy = y - cy, r = (dx * dx + dy * dy).squareRoot(), a = atan2(dy, dx), t = (r - inner) / (outer - inner)
        var c = ground.to(deep, smooth(0.25, 1.25, 0.8 * x + 0.5 * (1 - y)))
        // its light on the ground
        c = c.to(light, 0.42 * exp(-pow(max(r - outer, 0) / 0.13, 2)))
        // the body turns from bright to almost gone around the circle, soft on its inner side
        let turn = 0.5 + 0.5 * cos(a + 0.9 + p.0 * 0.3)
        let cover = smooth(-0.45, 0.55, t) * (1 - smooth(0.93, 1.05, t))
        c = c.to(deep, 0.45 * (1 - smooth(-1.1, 0.1, t)))
        c = c.to(light.to(glow, 0.9 * turn * smooth(0.1, 0.8, t)), cover * (0.35 + 0.65 * turn))
        return c.to(RGB(1, 1, 1), 0.30 * turn * turn * exp(-pow((t - 0.72) / 0.16, 2)))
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
