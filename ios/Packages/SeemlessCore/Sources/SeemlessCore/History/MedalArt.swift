import Foundation

/// Port of core/recap/MedalArt.kt: medal outlines per category as drawing commands, so every
/// platform draws the same artwork, plus colour, tier and the short milestone label.
public enum MedalArt {
    public enum Op: Equatable { case moveTo(Double, Double), lineTo(Double, Double), quadTo(Double, Double, Double, Double), close, circle(Double, Double, Double), roundRect(Double, Double, Double, Double, Double) }

    /// 0xRRGGBB colour of a category.
    public static func hue(_ c: AchievementCategory) -> Int {
        switch c {
        case .time: return 0xFF9F0A; case .artists: return 0xBF5AF2; case .tracks: return 0x0A84FF; case .albums: return 0x30D158
        case .genres: return 0xFF375F; case .days: return 0x64D2FF; case .recaps: return 0xFFD60A; case .seamless: return 0x8E7CFF
        case .plays: return 0x5E5CE6; case .collection: return 0xAC8E68
        }
    }

    public static func tier(_ a: AchievementState) -> (Int, Int) {
        let same = Achievements.all.filter { $0.category == a.def.category && $0.measure == a.def.measure }
        return (max((same.firstIndex { $0.id == a.def.id } ?? 0) + 1, 1), same.count)
    }

    public static func short(_ n: Int) -> String {
        if n >= 1000 && n % 1000 == 0 { return "\(n / 1000)K" }
        if n >= 1000 { return String(format: "%.1fK", Double(n) / 1000) }
        return "\(n)"
    }

    public static func outline(_ c: AchievementCategory, size: Double) -> [Op] {
        let cx = size / 2, cy = size / 2, r = size * 0.46
        func polygon(_ n: Int, inner: Double = 1, rot: Double = -Double.pi / 2) -> [Op] {
            let pts = inner < 1 ? n * 2 : n
            return (0..<pts).map { i -> Op in
                let rr = inner < 1 && i % 2 == 1 ? r * inner : r
                let a = rot + 2 * Double.pi * Double(i) / Double(pts)
                let x = cx + rr * cos(a), y = cy + rr * sin(a)
                return i == 0 ? .moveTo(x, y) : .lineTo(x, y)
            } + [.close]
        }
        switch c {
        case .time: return polygon(12, inner: 0.86)
        case .plays: return polygon(6)
        case .artists: return polygon(5, inner: 0.62)
        case .tracks: return polygon(8, rot: -Double.pi / 8)
        case .genres: return polygon(4)
        case .days: return [.roundRect(cx - r * 0.86, cy - r * 0.86, cx + r * 0.86, cy + r * 0.86, r * 0.3)]
        case .recaps: return [.moveTo(cx, cy - r), .lineTo(cx + r * 0.85, cy - r * 0.6), .lineTo(cx + r * 0.75, cy + r * 0.25),
                              .quadTo(cx + r * 0.45, cy + r * 0.8, cx, cy + r), .quadTo(cx - r * 0.45, cy + r * 0.8, cx - r * 0.75, cy + r * 0.25),
                              .lineTo(cx - r * 0.85, cy - r * 0.6), .close]
        case .seamless: return polygon(16, inner: 0.9)
        case .collection: return polygon(6, rot: 0)
        case .albums: return [.circle(cx, cy, r)]
        }
    }

    public static func lighten(_ c: Int) -> Int {
        func l(_ v: Int) -> Int { v + (255 - v) * 2 / 5 }
        return l(c >> 16 & 0xFF) << 16 | l(c >> 8 & 0xFF) << 8 | l(c & 0xFF)
    }
}
