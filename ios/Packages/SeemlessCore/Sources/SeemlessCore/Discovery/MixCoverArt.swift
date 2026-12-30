import Foundation

/// The picture behind a mix's name: every mix is a world of its own, worked out point by point. Rotations have a ring
/// like a record's grooves, Chill is an ocean, Energy is lava, Late Night has its cities lit. No image files, nothing
/// copied; the same mix always looks the same.
public enum MixCoverArt {
    /// Where the world stands: under and right of the name on a cover, smaller where the name takes two lines, and in
    /// the middle on top of the mix's page.
    public enum Place: String, Sendable { case cover, longName, page }

    /// `size` × `size` points, four bytes each (red, green, blue, 255).
    public static func render(_ id: String, size: Int, place: Place = .cover) -> [UInt8] { draw(world(id), max(size, 1), place) }

    typealias V = SIMD3<Double>
    enum Kind { case gas, swirl, ocean, ice, lava, city }
    struct World { var kind: Kind, sky: [V], land: [V], air: V, seed: Double; var tilt = 0.4; var ring = false; var bands = 1.9; var shift = 0.6 }

    static func world(_ id: String) -> World {
        if let m = SeemlessMix(rawValue: id) {
            switch m {
            case .favorites: return World(kind: .swirl, sky: [X(0x2B0838), X(0x86195E), X(0xF2607F)], land: [X(0x6E0F4F), X(0xE0356F), X(0xFF8FA3), X(0xFFE3DC)], air: X(0xFFB4C6), seed: 33)
            case .chill: return World(kind: .ocean, sky: [X(0x0A1440), X(0x20489A), X(0x5FA8E0)], land: [X(0x0B2C78), X(0x1766B8), X(0x39B7D6), X(0xF3FBFF)], air: X(0xA8E2FF), seed: 5)
            case .newMusic: return World(kind: .swirl, sky: [X(0x06263F), X(0x0C5E6E), X(0x4CC7A0)], land: [X(0x0A4A6B), X(0x14A38B), X(0x9BE36B), X(0xF4FFB8)], air: X(0xB8FFD8), seed: 21)
            case .energy: return World(kind: .lava, sky: [X(0x1E0620), X(0x74112A), X(0xF0502A)], land: [X(0x2A0B16), X(0x6B1420), X(0xFF5A1F), X(0xFFE27A)], air: X(0xFF9A5A), seed: 14)
            case .lateNight: return World(kind: .city, sky: [X(0x050818), X(0x141C4A), X(0x3B3A8C)], land: [X(0x070B22), X(0x141E4E), X(0xFFC36B), X(0x2A3A86)], air: X(0x8FA8FF), seed: 27)
            case .winter: return World(kind: .ice, sky: [X(0x0D1B3E), X(0x2F5B94), X(0xA5CFEA)], land: [X(0x6FA6D6), X(0xBFE0F5), X(0xFFFFFF), X(0x3E74B4)], air: X(0xE2F5FF), seed: 8)
            case .spring: return World(kind: .swirl, sky: [X(0x1C1240), X(0x7A3F86), X(0xF7A8C4)], land: [X(0x3E9A5B), X(0x9ED27C), X(0xFFC4DA), X(0xFFF3F6)], air: X(0xFFD6E6), seed: 41)
            case .summer: return World(kind: .ocean, sky: [X(0x0B2A5C), X(0x1C86B0), X(0xFFC46B)], land: [X(0x0A7FA6), X(0x18C0BE), X(0xFFD98A), X(0xFFFDF2)], air: X(0xFFE3A6), seed: 45)
            case .fall: return World(kind: .gas, sky: [X(0x1F0F24), X(0x6A2A2C), X(0xD9762F)], land: [X(0xF6C56B), X(0xC9562B), X(0x7A2A22), X(0xE8912F), X(0x4A1C24)], air: X(0xFFC185), seed: 52, tilt: -0.35)
            }
        }
        if id == SeemlessMix.rotation { return World(kind: .gas, sky: [X(0x1B1038), X(0x5A2350), X(0xB4532F)], land: [X(0xFFE7B5), X(0xF2B457), X(0xD9803A), X(0xFFD48A), X(0xA84F2A)], air: X(0xFFD79A), seed: 11, tilt: 0.42, ring: true) }
        let h = hash(id), a = Double(h % 997) / 997, seed = 60 + Double(h / 997 % 400) / 10
        let bands = 1.4 + Double(h / 7 % 100) / 60, shift = Double(h / 13 % 628) / 100
        if id.hasPrefix(SeemlessMix.rotation) {
            // the other Rotations: the same ringed world in another colour
            let hue = id == SeemlessMix.fastRotation ? 0.97 : id == SeemlessMix.slowRotation ? 0.62 : 0.36 + 0.55 * a
            return World(kind: .gas, sky: [hsv(hue - 0.06, 0.75, 0.20), hsv(hue - 0.02, 0.68, 0.42), hsv(hue + 0.03, 0.62, 0.78)],
                         land: [hsv(hue + 0.05, 0.16, 1), hsv(hue + 0.02, 0.48, 0.95), hsv(hue, 0.68, 0.80), hsv(hue + 0.06, 0.32, 1), hsv(hue - 0.03, 0.75, 0.48)], air: hsv(hue + 0.03, 0.32, 1), seed: seed, tilt: 0.42, ring: true, bands: bands, shift: shift)
        }
        if id == "daily" { return World(kind: .gas, sky: [X(0x2A1650), X(0x8A2F6B), X(0xF08A5D)], land: [X(0xFFE1B0), X(0xF79A6B), X(0xD9486E), X(0xFFC48A), X(0x8E2F7A)], air: X(0xFFC9A0), seed: 3) }
        // everything else has its own colours, and one of three kinds of ground
        let hue = 0.45 + 0.62 * a, two = hue + (h >> 20 & 1 == 0 ? 0.12 : -0.14)
        let kind: Kind = [.gas, .swirl, .ocean][Int((h >> 24) % 3)]
        let land = kind == .gas ? [hsv(two, 0.18, 1), hsv(two, 0.50, 0.96), hsv(hue, 0.70, 0.82), hsv(two + 0.05, 0.36, 1), hsv(hue - 0.05, 0.72, 0.50)]
            : [hsv(hue - 0.04, 0.82, 0.42), hsv(hue, 0.74, 0.78), hsv(two, 0.52, 0.96), hsv(two, 0.08, 1)]
        return World(kind: kind, sky: [hsv(hue - 0.05, 0.78, 0.20), hsv(hue, 0.70, 0.46), hsv(two, 0.58, 0.84)], land: land, air: hsv(two, 0.30, 1), seed: seed, tilt: 0.55 * a - 0.1, bands: bands, shift: shift)
    }

    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h ^ (h >> 31)
    }
    private static func X(_ h: Int) -> V { V(Double(h >> 16 & 255), Double(h >> 8 & 255), Double(h & 255)) / 255 }
    /// hue in turns, any number
    private static func hsv(_ h: Double, _ s: Double, _ v: Double) -> V {
        func c(_ n: Double) -> Double { let t = n + (h - h.rounded(.down)) * 6, k = t.truncatingRemainder(dividingBy: 6); return v - v * s * max(0, min(k, 4 - k, 1)) }
        return V(c(5), c(3), c(1))
    }
    private static func byte(_ x: Double) -> UInt8 { UInt8(min(max(x, 0), 1) * 255) }
    private static func sm(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
    private static func mix(_ a: V, _ b: V, _ t: Double) -> V { a + (b - a) * min(max(t, 0), 1) }
    private static func dot(_ a: V, _ b: V) -> Double { (a * b).sum() }
    private static func norm(_ a: V) -> V { a / dot(a, a).squareRoot() }
    private static func h3(_ x: Int, _ y: Int, _ z: Int) -> Double {
        var h = UInt64(bitPattern: Int64(x &* 73856093 ^ y &* 19349663 ^ z &* 83492791)); h = (h ^ (h >> 30)) &* 0xbf58476d1ce4e5b9; h = (h ^ (h >> 27)) &* 0x94d049bb133111eb; h ^= h >> 31
        return Double(h & 0xffffff) / Double(0xffffff)
    }
    private static func noise(_ p: V) -> Double {
        let fx = p.x.rounded(.down), fy = p.y.rounded(.down), fz = p.z.rounded(.down), i = Int(fx), j = Int(fy), k = Int(fz)
        func s(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        let u = s(p.x - fx), v = s(p.y - fy), w = s(p.z - fz)
        func l(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        return l(l(l(h3(i, j, k), h3(i+1, j, k), u), l(h3(i, j+1, k), h3(i+1, j+1, k), u), v), l(l(h3(i, j, k+1), h3(i+1, j, k+1), u), l(h3(i, j+1, k+1), h3(i+1, j+1, k+1), u), v), w)
    }
    private static func fbm(_ p: V, _ n: Int = 5) -> Double { var a = 0.5, s = 0.0, q = p; for _ in 0..<n { s += a * noise(q); q = q * 2.03 + V(1.7, 9.2, 3.1); a *= 0.5 }; return s }
    private static func ramp(_ c: [V], _ t: Double) -> V { let x = min(max(t, 0), 1) * Double(c.count - 1), i = min(Int(x), c.count - 2); return mix(c[i], c[i + 1], sm(0, 1, x - Double(i))) }

    private static func draw(_ w: World, _ n: Int, _ place: Place) -> [UInt8] {
        let page = place == .page, long = place == .longName
        let px = 1 / Double(n), cx = page ? 0.5 : long ? 0.755 : w.ring ? 0.60 : 0.645, cy = page ? 0.43 : long ? 0.76 : 0.655, R = (page ? 0.27 : long ? 0.19 : 0.275) * (w.ring ? 0.80 : 1)
        let three = Array(w.land.prefix(3)), twice = w.land + w.land, ringLand = [w.land[w.land.count - 1], w.land[2], w.land[1], w.land[0], w.land[1]]
        let L = norm(V(-0.62, -0.58, 0.55)), so = V(w.seed, w.seed * 1.7, w.seed * 0.3)
        var out = [UInt8](repeating: 255, count: n * n * 4)
        for j in 0..<n { for i in 0..<n {
            let x = (Double(i) + 0.5) * px, y = (Double(j) + 0.5) * px
            // sky: deep on top, its light gathers behind the world
            let cloud = fbm(V(x * 2.1, y * 2.6, w.seed), 4)
            let d0 = ((x - cx) * (x - cx) + (y - cy) * (y - cy)).squareRoot()
            // short steps: the compiler on the Mac gives up on long sums of numbers and vectors
            let halo: Double = 0.92 * exp(-pow(d0 / 0.52, 2)), veil: Double = 0.62 + 0.75 * cloud, low: Double = 0.30 * (y - 0.3) * cloud
            var c: V = ramp(w.sky, halo * veil + low)
            // stars, fewer where it is bright
            for (cell, amt) in [(26.0, 0.8), (54.0, 0.45)] {
                let gx = Int(x * cell), gy = Int(y * cell), a = h3(gx, gy, Int(w.seed)), b = h3(gy, gx, 77), k = h3(gx, gy, 9 + Int(w.seed * 10))
                if k > 0.93 {
                    let sx: Double = (Double(gx) + 0.2 + 0.6 * a) / cell, sy: Double = (Double(gy) + 0.2 + 0.6 * b) / cell
                    let ex: Double = x - sx, ey: Double = y - sy, dd: Double = (ex * ex + ey * ey).squareRoot()
                    let wide: Double = 0.0014 + 0.0016 * (k - 0.93) * 14
                    let glow: Double = amt * exp(-pow(dd / wide, 2)), dim: Double = 1 - 0.6 * sm(0.0, 0.4, 0.45 - d0)
                    c += V(repeating: glow) * dim
                }
            }
            let q = V((x - cx) / R, (y - cy) / R, 0), r = (q.x * q.x + q.y * q.y).squareRoot()
            let face = 0.5 + 0.5 * (r > 0 ? -(q.x * 0.73 + q.y * 0.68) / r : 0)
            // the ring: record grooves around the world
            let ct = cos(w.tilt), st = sin(w.tilt)
            let u = q.x * ct - q.y * st, v = (q.x * st + q.y * ct) / 0.27, rr = (u * u + v * v).squareRoot()
            var ringA = 0.0, ringC = V(0, 0, 0)
            if w.ring {
                let t = (rr - 1.32) / (1.78 - 1.32)
                ringA = sm(-0.01, 0.03, t) * (1 - sm(0.97, 1.01, t))
                let groove = 0.62 + 0.38 * sin(t * 46), gap = 1 - 0.85 * exp(-pow((t - 0.62) / 0.03, 2))
                let shine = 0.55 + 0.75 * pow(abs(cos(atan2(v, u) - 0.75)), 6)
                ringC = ramp(ringLand, t) * groove * shine
                ringA *= gap * 0.96
                if v < 0 { c = mix(c, ringC, ringA) }
            }
            // light around the world
            if r > 1 {
                let fade: Double = 0.55 * exp(-max(r - 1, 0) / 0.16), side: Double = 0.15 + 0.85 * face * face
                c += w.air * (fade * side)
            }
            let cover = min(max((1 - r) * R / px + 0.5, 0), 1)
            if cover > 0 {
                let rc = min(r, 0.9999), z = (1 - rc * rc).squareRoot()
                let N = V(q.x, q.y, z), T = V(N.x * ct - N.y * st, N.x * st + N.y * ct, N.z)
                let lit = sm(-0.18, 0.95, dot(N, L))
                var s = V(0, 0, 0), own = V(0, 0, 0)
                let warp = V(fbm(T * 2.2 + so, 4), fbm(T * 2.2 + so + V(5.2, 1.3, 2.8), 4), 0)
                switch w.kind {
                case .gas:
                    let curl: Double = fbm(V(T.x * 3, T.y * 14, T.z * 3) + so, 4) - 0.5, lat: Double = T.y * 3.1 + 1.1 * (warp.x - 0.5) + 0.35 * curl
                    let wave: Double = 0.5 + 0.5 * sin(lat * w.bands + w.shift), fine: Double = 0.90 + 0.25 * fbm(V(T.x * 4, T.y * 30, T.z * 4) + so, 3)
                    s = ramp(twice, wave) * fine
                case .swirl:
                    let f = fbm(T * 1.6 + warp * 3.4 + so, 5)
                    s = ramp(w.land, sm(0.24, 0.74, f))
                case .ocean:
                    let f = fbm(T * 1.9 + warp * 1.1 + so, 5), cl = sm(0.50, 0.70, fbm(V(T.x * 2.2, T.y * 4.2, T.z * 2.2) + warp * 2.2 + so * 2, 5))
                    s = mix(ramp(three, sm(0.3, 0.7, f)), w.land[3], 0.92 * cl)
                    let H: V = norm(L + V(0, 0, 1)), gleam: Double = 0.45 * pow(max(dot(N, H), 0), 40) * (1 - cl); s += V(repeating: gleam)
                case .ice:
                    let f = fbm(T * 2.0 + warp * 1.4 + so, 5), rg = 1 - abs(2 * fbm(T * 2.6 + warp + so * 3, 5) - 1)
                    s = mix(ramp(three, sm(0.28, 0.62, f)), w.land[3], 0.75 * sm(0.90, 0.99, rg))
                case .lava:
                    let rg = 1 - abs(2 * fbm(T * 2.3 + warp * 1.3 + so, 5) - 1)
                    s = mix(w.land[0], w.land[1], fbm(T * 5 + so, 4))
                    let g = sm(0.80, 0.985, rg); own = mix(w.land[2], w.land[3], sm(0.55, 1, g)) * g
                case .city:
                    let f = fbm(T * 1.8 + warp + so, 5); s = mix(w.land[1], w.land[3], sm(0.4, 0.62, f)) * 1.1
                    let gsz = 30.0, lo = atan2(T.x, T.z) * gsz * 0.5, la = asin(min(max(T.y, -1), 1)) * gsz * 0.6, a = h3(Int(lo.rounded(.down)), Int(la.rounded(.down)), 4)
                    let fx = lo - lo.rounded(.down) - 0.5, fy = la - la.rounded(.down) - 0.5
                    let lamp: Double = a > 0.45 ? 1.25 : 0.1, spot: Double = exp(-(fx * fx + fy * fy) / 0.045)
                    let night: Double = (1 - 0.7 * lit), edge: Double = sm(0.05, 0.4, z), town: Double = sm(0.46, 0.60, f) * lamp * spot
                    own = w.land[2] * town * night * edge
                }
                let day: Double = 0.13 + 1.0 * lit, rim: Double = 0.4 + 0.6 * pow(1 - z, 1.5), dusk: Double = 0.22 * (1 - lit) * rim
                let bounce: V = mix(w.sky[1], w.sky[2], 0.4) * dusk
                var b: V = s * day
                b += own; b += bounce
                if w.ring { // the ring's shadow on the world
                    let v2 = (T.y + 0.10) / 0.27, sh = exp(-pow((v2 - 0.35) / 0.42, 2)); b *= 1 - 0.38 * sh * lit }
                let haze: Double = 0.80 * pow(1 - z, 2.6), sunny: Double = 0.12 + 0.88 * lit
                b = mix(b, w.air, haze * sunny)
                c = mix(c, b, cover)
            }
            if w.ring, v >= 0 { c = mix(c, ringC, ringA) }
            let k = 4 * (j * n + i); out[k] = byte(c.x); out[k + 1] = byte(c.y); out[k + 2] = byte(c.z)
        } }
        return out
    }
}
