import Foundation

/// The picture behind a mix's name: every mix is a planet, drawn with as little as possible. A soft ball of two
/// colours, one simple sign of its own (a ring, a moon, waves, a cap of ice…) and a quiet sky. No image files, nothing
/// copied; the same mix always looks the same.
public enum MixCoverArt {
    /// Where the planet stands: under and right of the name on a cover, smaller where the name takes two lines, and in
    /// the middle on top of the mix's page.
    public enum Place: String, Sendable { case cover, longName, page }

    /// `size` × `size` points, four bytes each (red, green, blue, 255).
    /// `time` runs from 0 to 1 through one slow round of the planet; 1 is 0 again, so a clip of it has no seam.
    public static func render(_ id: String, size: Int, place: Place = .cover, time: Double = 0) -> [UInt8] { draw(planet(id), max(size, 1), place, time) }
    /// What a drawing on the graphics chip needs: which sign, its tilt, and the five colours (ground above and below, lit, shaded, sign).
    public struct Look: Equatable, Sendable { public let sign: Int, tilt: Float, colours: [SIMD3<Float>] }
    public static func look(_ id: String) -> Look {
        let p: Planet = planet(id)
        let l: [V] = [p.sky.0, p.sky.1, p.a, p.b, p.c]
        let n: Int = Sign.allCases.firstIndex(of: p.sign) ?? 0
        return Look(sign: n, tilt: Float(p.tilt), colours: l.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) })
    }
    /// How long one round takes, in seconds.
    public static let round: Double = 8

    typealias V = SIMD3<Double>
    /// The one thing that tells a planet from the others.
    enum Sign: CaseIterable { case ring, bands, moon, waves, cap, crescent, core, craters, halves, twin, swirl, orbits, heart, eclipse, petals, sunrise }
    /// `sky`: top and bottom of the ground. `a`: the lit colour, `b`: the shaded one, `c`: the sign's own.
    struct Planet { var sign: Sign, sky: (V, V), a: V, b: V, c: V; var tilt = -0.42 }

    static func planet(_ id: String) -> Planet {
        if let m = SeemlessMix(rawValue: id) {
            switch m {
            case .favorites: return Planet(sign: .heart, sky: (X(0x3A0B3F), X(0xA62463)), a: X(0xFF9DB0), b: X(0xD92B66), c: X(0xFFF0F0))
            case .chill: return Planet(sign: .waves, sky: (X(0x0C1B52), X(0x2A67B8)), a: X(0xA9E6FF), b: X(0x3C8FE0), c: X(0x1C56B0))
            case .newMusic: return Planet(sign: .sunrise, sky: (X(0x06303F), X(0x12806F)), a: X(0xE9FFB0), b: X(0x35C08A), c: X(0xFFFFFF))
            case .energy: return Planet(sign: .core, sky: (X(0x3A0820), X(0xB32A24)), a: X(0xFF8A3D), b: X(0xD62F2A), c: X(0xFFE681))
            case .lateNight: return Planet(sign: .crescent, sky: (X(0x070A20), X(0x28286E)), a: X(0xDCE0FF), b: X(0x1B1D52), c: X(0x9FA8FF))
            case .winter: return Planet(sign: .cap, sky: (X(0x12295A), X(0x5E97CC)), a: X(0xC4E4F8), b: X(0x6BA3D8), c: X(0xFFFFFF))
            case .spring: return Planet(sign: .petals, sky: (X(0x3B2A66), X(0xC77BA8)), a: X(0xC9F0A8), b: X(0x5DB57A), c: X(0xFFD3E4))
            case .summer: return Planet(sign: .halves, sky: (X(0x0A4A7A), X(0x2FB4C6)), a: X(0xFFE08A), b: X(0xFFB03B), c: X(0x17A2B8))
            case .fall: return Planet(sign: .bands, sky: (X(0x33141F), X(0xA0482A)), a: X(0xFFC46B), b: X(0xD4642C), c: X(0x8E3422))
            }
        }
        switch id {
        case SeemlessMix.rotation: return Planet(sign: .ring, sky: (X(0x2A1340), X(0xA2493C)), a: X(0xFFDE9A), b: X(0xE58A3C), c: X(0xFFEBC4))
        case SeemlessMix.fastRotation: return Planet(sign: .ring, sky: (X(0x3A0A2C), X(0xB62B4A)), a: X(0xFFB3A6), b: X(0xF0405A), c: X(0xFFE0D6))
        case SeemlessMix.slowRotation: return Planet(sign: .ring, sky: (X(0x101A4C), X(0x3C5DB4)), a: X(0xBFD2FF), b: X(0x5F83EA), c: X(0xE6EDFF))
        case "daily": return Planet(sign: .moon, sky: (X(0x3A1A5E), X(0xD1607A)), a: X(0xFFD9A8), b: X(0xF27F72), c: X(0xFFF3DC))
        case "onRepeat": return Planet(sign: .orbits, sky: (X(0x0B2B4A), X(0x1F8C9C)), a: X(0xB8F5EA), b: X(0x2FB3B8), c: X(0xE9FFFB))
        case "rediscover": return Planet(sign: .eclipse, sky: (X(0x1D1238), X(0x5C3A8E)), a: X(0xFFD9A0), b: X(0x2A1A4E), c: X(0xFFE9C6))
        case "discoveries": return Planet(sign: .twin, sky: (X(0x14234F), X(0x6A56B8)), a: X(0xC8B8FF), b: X(0x7D63E0), c: X(0xFFB9A3))
        default: break
        }
        // everything else: its own colours and one of the simple signs
        let h: UInt64 = hash(id)
        let part: Double = Double(h % 997) / 997
        let hue: Double = 0.45 + 0.62 * part
        let step: Double = (h >> 20) & 1 == 0 ? 0.10 : -0.12
        let two: Double = hue + step
        let kinds: [Sign] = [.bands, .moon, .craters, .halves, .swirl, .orbits, .twin, .cap, .core, .waves, .sunrise, .crescent, .ring]
        let pick: Int = Int((h >> 24) % UInt64(kinds.count))
        let sign: Sign = id.hasPrefix(SeemlessMix.rotation) ? .ring : kinds[pick]
        let sky: (V, V) = (hsv(hue - 0.05, 0.75, 0.30), hsv(hue, 0.62, 0.68))
        let lit: V = hsv(two, 0.30, 1)
        let shade: V = sign == .crescent ? hsv(hue - 0.03, 0.72, 0.36) : hsv(two + 0.02, 0.62, 0.84)
        let deep: Bool = sign == .bands || sign == .halves || sign == .waves
        let own: V = deep ? hsv(hue + 0.02, 0.70, 0.58) : hsv(two + 0.06, 0.12, 1)
        let turn: Double = Double((h >> 32) & 255) / 255
        return Planet(sign: sign, sky: sky, a: lit, b: shade, c: own, tilt: -0.55 + 0.3 * turn)
    }

    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h ^ (h >> 31)
    }
    private static func X(_ h: Int) -> V {
        let r: Double = Double((h >> 16) & 255) / 255
        let g: Double = Double((h >> 8) & 255) / 255
        let b: Double = Double(h & 255) / 255
        return V(r, g, b)
    }
    /// hue in turns, any number
    private static func hsv(_ h: Double, _ s: Double, _ v: Double) -> V {
        let six: Double = (h - h.rounded(.down)) * 6
        return V(channel(5, six, s, v), channel(3, six, s, v), channel(1, six, s, v))
    }
    private static func channel(_ n: Double, _ six: Double, _ s: Double, _ v: Double) -> Double {
        let k: Double = (n + six).truncatingRemainder(dividingBy: 6)
        let m: Double = max(0, min(k, min(4 - k, 1)))
        return v - v * s * m
    }
    private static func unit(_ x: Double) -> Double { x < 0 ? 0 : x > 1 ? 1 : x }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t: Double = unit((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }
    private static func mix(_ a: V, _ b: V, _ t: Double) -> V {
        let k: Double = unit(t)
        let d: V = b - a
        return a + d * k
    }
    private static func length(_ x: Double, _ y: Double) -> Double {
        let s: Double = x * x + y * y
        return s.squareRoot()
    }
    /// distance to the edge of a circle, inside is negative
    private static func disc(_ x: Double, _ y: Double, _ cx: Double, _ cy: Double, _ r: Double) -> Double { length(x - cx, y - cy) - r }
    /// distance to a heart about one unit tall, its point at the bottom
    private static func heart(_ x: Double, _ y: Double) -> Double {
        let hx: Double = abs(x)
        let hy: Double = 0.55 - y
        if hx + hy > 1 { return length(hx - 0.25, hy - 0.75) - 0.35355 }
        let m: Double = 0.5 * max(hx + hy, 0)
        let near: Double = min(length(hx, hy - 1), length(hx - m, hy - m))
        return hx < hy ? -near : near
    }
    /// how dark a ball is at a point, in soft light from the upper left
    private static func dim(_ x: Double, _ y: Double) -> Double { smooth(0.05, 1.5, length(x + 0.42, y + 0.46)) }

    /// One picture being drawn: where its planet stands, and the shapes on and around it. `x`, `y` are counted from
    /// the planet's middle in its own radius; `u`, `v` are the same point turned with its axis.
    private struct Pen {
        let p: Planet
        /// one point of the picture, in radii
        let e: Double
        /// where in its round the planet is, as an angle
        let a: Double
        /// how much of a point is inside, from its distance to the edge
        func cover(_ d: Double) -> Double { MixCoverArt.unit(0.5 - d / e) }

        /// a flat hoop around the planet: its half behind (`front` false) or before it
        func hoop(_ c: V, _ u: Double, _ v: Double, _ dark: Double, _ at: Double, _ w: Double, _ flat: Double, _ front: Bool, _ alpha: Double) -> V {
            if (v >= 0) != front { return c }
            let k: Double = length(u, v / flat)
            let across: Double = flat + (1 - flat) * abs(u) / max(k, 0.001)
            let far: Double = abs((k - at) * across)
            let thick: Double = flat + (1 - flat) * min(abs(u) / at, 1)
            // a soft light goes round with the ring
            let light: Double = p.sign == .ring ? 0.5 + 0.5 * cos(atan2(v / flat, u) - a - 2.4) : 0
            let tone: V = mix(p.c, p.b, 0.25 + 0.3 * dark)
            let lit: V = mix(tone, V(1, 1, 1), 0.55 * light * light * light)
            return mix(c, lit, cover(far - w * thick) * alpha)
        }
        func hoops(_ c: V, _ u: Double, _ v: Double, _ dark: Double, _ front: Bool) -> V {
            if p.sign == .ring { return hoop(c, u, v, dark, 1.62, 0.17, 0.27 + 0.06 * sin(a), front, 1) }
            guard p.sign == .orbits else { return c }
            let one: V = hoop(c, u, v, dark, 1.38, 0.016, 0.30, front, 0.9)
            return hoop(one, u, v, dark, 1.72, 0.016, 0.30, front, 0.7)
        }
        /// what circles the planet: `front` is its half round before it
        func satellites(_ c: V, _ x: Double, _ y: Double, _ u: Double, _ v: Double, _ front: Bool) -> V {
            switch p.sign {
            case .ring:
                // a small moon runs along the ring
                let t: Double = 0.75 + a
                if (sin(t) >= 0) != front { return c }
                let flat: Double = 0.27 + 0.06 * sin(a)
                let mx: Double = 1.62 * cos(t)
                let my: Double = 1.62 * flat * sin(t)
                let shine: V = mix(mix(p.c, V(1, 1, 1), 0.7), p.b, 0.35 * MixCoverArt.dim((u - mx) / 0.17, (v - my) / 0.17))
                return mix(c, shine, cover(disc(u, v, mx, my, 0.17)))
            case .orbits:
                let one: Double = 0.56 + 2 * a
                let two: Double = 3.69 + a
                var o: V = c
                if (sin(one) >= 0) == front { o = mix(o, p.c, cover(disc(u, v, 1.38 * cos(one), 0.414 * sin(one), 0.10))) }
                if (sin(two) >= 0) == front { o = mix(o, p.c, cover(disc(u, v, 1.72 * cos(two), 0.516 * sin(two), 0.07))) }
                return o
            case .moon:
                if (sin(a) >= 0) != front { return c }
                let along: Double = 1.28 * cos(a)
                let over: Double = 0.42 * sin(a)
                return ball(c, x, y, 0.741 * along + 0.672 * over, 0.741 * over - 0.672 * along, 0.25, 0.55)
            case .twin:
                let t: Double = 2.2 + a
                if (sin(t) >= 0) != front { return c }
                let along: Double = 1.5 * cos(t)
                let over: Double = 0.5 * sin(t)
                return ball(c, x, y, 0.94 * along + 0.34 * over, 0.94 * over - 0.34 * along, 0.46, 0.5)
            default: return c
            }
        }
        /// a hole on the turning ground, given by its place on the ball
        func hole(_ g: V, _ x: Double, _ y: Double, _ back: Bool, _ size: Double) -> Double {
            let s: Double = 1 - x * x - y * y
            let z: Double = s.squareRoot()
            let h: V = back ? V(-x, -y, -z) : V(x, y, z)
            let d: V = g - h
            let far: Double = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
            return 0.75 * cover(far - size)
        }
        func ball(_ c: V, _ x: Double, _ y: Double, _ cx: Double, _ cy: Double, _ r: Double, _ shade: Double) -> V {
            let dark: Double = MixCoverArt.dim((x - cx) / r, (y - cy) / r)
            let tone: V = mix(p.c, mix(p.c, p.b, shade), dark)
            return mix(c, tone, cover(disc(x, y, cx, cy, r)))
        }
        /// the planet itself with its sign
        func body(_ x: Double, _ y: Double, _ u: Double, _ v: Double, _ r: Double, _ dark: Double) -> V {
            var o: V = mix(p.a, p.b, dark)
            let ca: Double = cos(a), sa: Double = sin(a)
            // the same point on the ground of a ball that turns from left to right
            let deep: Double = max(1 - x * x - y * y, 0).squareRoot()
            let ground = V(x * ca - deep * sa, y, x * sa + deep * ca)
            switch p.sign {
            case .bands:
                let tone: V = mix(p.c, p.b, 0.25)
                let bend: Double = 0.10 * (1 - u * u) + 0.07 * sin(u * 3 - a)
                o = mix(o, tone, 0.85 * cover(abs(v + bend + 0.42) - 0.11))
                o = mix(o, tone, 0.85 * cover(abs(v + bend - 0.02) - 0.17))
                o = mix(o, tone, 0.85 * cover(abs(v + bend - 0.50) - 0.09))
            case .waves:
                for k in 0..<3 {
                    let n: Double = Double(k)
                    let pace: Double = k == 1 ? 2 : 1
                    let swell: Double = 0.08 * sin(x * 4.6 + n * 2.1 + pace * a)
                    let level: Double = 0.37 * n - 0.12
                    o = mix(o, mix(p.b, p.c, 0.35 + 0.32 * n), cover(level + swell - y))
                }
            case .cap:
                let edge: Double = 0.16 * u * u - 0.09 * sin(u * 6 + a)
                o = mix(o, p.c, cover(v + 0.52 + edge))
                o = mix(o, p.c, cover(0.80 + 0.10 * u * u - v))
            case .crescent:
                // the shadow goes round, and the lit edge with it
                let sx: Double = 0.36 * ca - 0.20 * sa
                let sy: Double = 0.36 * sa + 0.20 * ca
                o = mix(p.b, mix(p.a, p.c, dark), cover(-disc(x, y, sx, sy, 0.94)))
            case .core:
                o = mix(o, mix(p.a, p.c, 0.34), cover(r - 0.74 - 0.05 * sin(2 * a)))
                o = mix(o, mix(p.a, p.c, 0.68), cover(r - 0.50 - 0.05 * sin(2 * a + 0.9)))
                o = mix(o, p.c, cover(r - 0.27 - 0.05 * sin(2 * a + 1.8)))
            case .craters:
                let tone: V = mix(p.b, p.sky.0, 0.28)
                for back in [false, true] {
                    o = mix(o, tone, hole(ground, -0.30, -0.28, back, 0.24))
                    o = mix(o, tone, hole(ground, 0.34, 0.10, back, 0.17))
                    o = mix(o, tone, hole(ground, -0.12, 0.46, back, 0.13))
                    o = mix(o, tone, hole(ground, 0.22, -0.54, back, 0.09))
                }
            case .halves:
                let shore: Double = 0.10 + 0.11 * sin(u * 3.4 + a)
                o = mix(o, mix(p.c, p.sky.0, 0.30 * dark), cover(shore - v))
            case .swirl:
                let s: Double = 0.5 + 0.5 * sin(atan2(y, x) * 2 + r * 5.2 - 2 * a)
                let soft: Double = 0.5 * min(e * 3 / max(r, 0.05), 0.5)
                o = mix(o, p.c, 0.62 * smooth(0.5 - soft, 0.5 + soft, s))
            case .heart:
                // one on each side, so one always comes round
                let side: Double = ground.z >= 0 ? ground.x : -ground.x
                o = mix(o, p.c, 0.95 * cover(heart(side / 1.05, (y - 0.04) / 1.05) * 1.05))
            case .eclipse:
                o = mix(p.b, p.sky.0, 0.35)
            case .petals:
                let w: Double = abs(cos(2.5 * (atan2(y, x) - 0.3 - 0.4 * a)))
                let leaf: Double = 0.62 * (0.55 + 0.45 * pow(w, 0.8))
                o = mix(o, p.c, cover(r - leaf))
                o = mix(o, mix(p.a, V(1, 0.85, 0.35), 0.8), cover(r - 0.15))
            case .sunrise:
                let lx: Double = -0.62 * (ca - sa)
                let ly: Double = -0.62 * (sa + ca)
                o = mix(o, p.c, 0.30 * cover(disc(x, y, lx, ly, 1.405)))
                o = mix(o, p.c, 0.42 * cover(disc(x, y, lx, ly, 0.97)))
                o = mix(o, p.c, 0.54 * cover(disc(x, y, lx, ly, 0.564)))
            case .ring, .orbits, .moon, .twin: break
            }
            return o
        }
        /// the light that comes round a planet standing before its sun
        func corona(_ c: V, _ x: Double, _ y: Double, _ r: Double, _ on: Double) -> V {
            switch p.sign {
            case .eclipse:
                let k: Double = max(r - 1, 0)
                let gx: Double = 0.6 * cos(a) + 0.8 * sin(a)
                let gy: Double = 0.6 * sin(a) - 0.8 * cos(a)
                let side: Double = (x * gx + y * gy) / max(r, 0.001)
                let glow: Double = 0.95 * exp(-k / 0.035) + 0.40 * exp(-k / 0.22)
                let lit: Double = 0.625 + 0.375 * side
                return mix(c, p.c, (1 - on) * glow * lit)
            default: return c
            }
        }
    }

    /// x, y and brightness: the same few everywhere, never behind the name
    private static let pageStars: [V] = [V(0.10, 0.30, 1), V(0.88, 0.22, 0.8), V(0.20, 0.66, 0.7), V(0.84, 0.62, 1), V(0.13, 0.12, 0.6)]
    private static let coverStars: [V] = [V(0.90, 0.10, 1), V(0.74, 0.20, 0.6), V(0.94, 0.33, 0.7), V(0.12, 0.90, 0.9), V(0.28, 0.76, 0.6), V(0.09, 0.66, 0.6)]

    private static func draw(_ p: Planet, _ n: Int, _ place: Place, _ time: Double) -> [UInt8] {
        let px: Double = 1 / Double(n)
        let wide: Bool = p.sign == .ring || p.sign == .orbits
        var radius: Double, cx: Double, cy: Double
        switch place {
        case .page: radius = 0.265; cx = 0.5; cy = 0.43
        case .longName: radius = 0.165; cx = wide ? 0.745 : 0.79; cy = wide ? 0.815 : 0.80
        case .cover: radius = 0.27; cx = wide ? 0.63 : 0.66; cy = wide ? 0.71 : 0.675
        }
        if wide { radius *= 0.78 }
        // the whole planet goes round a very small circle
        let a: Double = 2 * Double.pi * (time - time.rounded(.down))
        cx += 0.018 * (cos(a) - 1)
        cy += 0.018 * sin(a)
        let lean: Double = p.sign == .ring ? p.tilt + 0.12 * sin(a) : p.tilt
        let pen = Pen(p: p, e: px / radius, a: a)
        let ct: Double = cos(lean), st: Double = sin(lean)
        let air: Double = p.sign == .crescent ? 0.11 : 0.22
        let stars: [V] = place == .page ? pageStars : coverStars
        let white = V(1, 1, 1)
        var out = [UInt8](repeating: 255, count: n * n * 4)
        for j in 0..<n {
            let y: Double = (Double(j) + 0.5) * px
            for i in 0..<n {
                let x: Double = (Double(i) + 0.5) * px
                var c: V = mix(p.sky.0, p.sky.1, smooth(-0.1, 1.25, 0.35 * x + 0.8 * y))
                for s in stars {
                    let d: Double = length(x - s.x, y - s.y)
                    let dot: Double = unit((0.0042 * s.z - d) / px + 0.5)
                    if dot > 0 { c = mix(c, white, 0.75 * s.z * dot) }
                }
                let qx: Double = (x - cx) / radius
                let qy: Double = (y - cy) / radius
                let r: Double = length(qx, qy)
                let u: Double = qx * ct - qy * st
                let v: Double = qx * st + qy * ct
                c = mix(c, p.a, air * exp(-max(r - 1, 0) / 0.34))
                let on: Double = pen.cover(r - 1)
                let dark: Double = dim(qx, qy)
                c = pen.hoops(c, u, v, dark, false)
                c = pen.satellites(c, qx, qy, u, v, false)
                if on > 0 { c = mix(c, pen.body(qx, qy, u, v, r, dark), on) }
                c = pen.hoops(c, u, v, dark, true)
                c = pen.satellites(c, qx, qy, u, v, true)
                c = pen.corona(c, qx, qy, r, on)
                let k: Int = 4 * (j * n + i)
                out[k] = UInt8(unit(c.x) * 255)
                out[k + 1] = UInt8(unit(c.y) * 255)
                out[k + 2] = UInt8(unit(c.z) * 255)
            }
        }
        return out
    }
}
