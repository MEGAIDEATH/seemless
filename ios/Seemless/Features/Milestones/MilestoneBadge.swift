import SwiftUI
import SeemlessCore

/// A collectible badge: a coin of coloured glass with its goal in the middle and the series' own line
/// pattern around it. The colour goes from violet over blue and green to gold as the goals get harder;
/// a goal not reached yet is grey.
struct MilestoneBadge: View {
    let milestone: Milestone
    let reached: Bool
    let size: CGFloat

    private struct Tint { let dark: Color, main: Color, light: Color, shine: Color }
    private static let tints: [Tint] = [
        Tint(dark: Color(hex: 0x4B1D95), main: Color(hex: 0x8B45E8), light: Color(hex: 0xD9B8FF), shine: Color(hex: 0x4FD1E8)),
        Tint(dark: Color(hex: 0x3A2A9E), main: Color(hex: 0x5B5BE6), light: Color(hex: 0xC2C6FF), shine: Color(hex: 0xC77DFF)),
        Tint(dark: Color(hex: 0x12509E), main: Color(hex: 0x2F8FE8), light: Color(hex: 0xB9DEFF), shine: Color(hex: 0x9D7BFF)),
        Tint(dark: Color(hex: 0x0B6B78), main: Color(hex: 0x18A9B8), light: Color(hex: 0xB5F1F2), shine: Color(hex: 0xF2E35A)),
        Tint(dark: Color(hex: 0x17672F), main: Color(hex: 0x2FA84F), light: Color(hex: 0xC4F2C6), shine: Color(hex: 0xF5E04A)),
        Tint(dark: Color(hex: 0x9A3412), main: Color(hex: 0xEB7A2E), light: Color(hex: 0xFFDDB8), shine: Color(hex: 0xFF5C8A)),
        Tint(dark: Color(hex: 0x8A5A00), main: Color(hex: 0xD9A014), light: Color(hex: 0xFFF0B0), shine: Color(hex: 0xFF9F5A)),
    ]
    private static let locked = Tint(dark: Color(hex: 0x4A4A4E), main: Color(hex: 0x7C7C82), light: Color(hex: 0xD4D4D8), shine: Color(hex: 0xFFFFFF))

    var body: some View {
        // the last goal of a series is always gold
        let last = milestone.tier == Milestones.all.filter { $0.series == milestone.series }.count - 1
        let t = reached ? Self.tints[last ? Self.tints.count - 1 : min(milestone.tier, Self.tints.count - 2)] : Self.locked
        Canvas(rendersAsynchronously: false) { ctx, s in draw(&ctx, s.width, t) }
            .frame(width: size, height: size)
            .opacity(reached ? 1 : 0.75)
            .accessibilityElement()
            .accessibilityLabel(milestone.label + (reached ? "" : ", not reached yet"))
    }

    private func draw(_ ctx: inout GraphicsContext, _ s: CGFloat, _ t: Tint) {
        func disc(_ c: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }
        let r = s * 0.465, back = CGPoint(x: s * 0.475, y: s * 0.51), c = CGPoint(x: s * 0.525, y: s * 0.49)
        let rim = Gradient(colors: [t.light, t.main, t.dark, t.main, t.shine, t.light, t.main, t.dark, t.light])
        // the coin's edge, seen a little from the left
        ctx.fill(disc(back, r), with: .conicGradient(Gradient(colors: [t.dark, t.main, t.dark, t.shine, t.dark, t.main, t.dark]), center: back, angle: .degrees(200)))
        // its rim and glass face
        ctx.fill(disc(c, r), with: .conicGradient(rim, center: c, angle: .degrees(-60)))
        let face = r * 0.9
        ctx.fill(disc(c, face), with: .color(t.light))
        ctx.fill(disc(c, face), with: .radialGradient(Gradient(colors: [.white, .white.opacity(0.75), t.light.opacity(0.2)]), center: CGPoint(x: c.x - r * 0.25, y: c.y - r * 0.3), startRadius: 0, endRadius: face * 1.5))
        var glint = ctx
        glint.clip(to: disc(c, face))
        glint.addFilter(.blur(radius: s * 0.035))
        glint.fill(disc(CGPoint(x: c.x + face * 0.85, y: c.y + face * 0.55), face * 0.4), with: .color(t.shine.opacity(0.45)))
        ctx.stroke(disc(c, face), with: .linearGradient(Gradient(colors: [t.dark.opacity(0.5), .white.opacity(0.9)]), startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: s, y: s)), lineWidth: s * 0.008)

        let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: [t.main, t.dark]), startPoint: CGPoint(x: c.x + face, y: c.y - face), endPoint: CGPoint(x: c.x - face, y: c.y + face))
        ctx.stroke(pattern(c, face), with: ink, style: StrokeStyle(lineWidth: max(0.8, s * 0.013), lineCap: .round, lineJoin: .round))
        let digits = CGFloat(milestone.number.count)
        let text = Text(milestone.number).font(.system(size: s * min(0.23, 0.92 / max(digits, 1)), weight: .regular, design: .rounded))
        var resolved = ctx.resolve(text)
        resolved.shading = ink
        ctx.draw(resolved, at: c)
    }

    /// The line pattern: stars for artists, clock ticks for time, rings for albums, sound waves for songs…
    private func pattern(_ c: CGPoint, _ face: CGFloat) -> Path {
        func at(_ a: Double, _ r: CGFloat) -> CGPoint { CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r) }
        let n = milestone.tier
        var p = Path()
        func star(_ points: Int, _ outer: CGFloat, _ inner: CGFloat, curved: Bool) {
            for i in 0..<points {
                let a = Double(i) / Double(points) * 2 * .pi - .pi / 2, b = a + .pi / Double(points), next = a + 2 * .pi / Double(points)
                if i == 0 { p.move(to: at(a, outer)) }
                if curved { p.addQuadCurve(to: at(next, outer), control: at(b, inner)) } else { p.addLine(to: at(b, inner)); p.addLine(to: at(next, outer)) }
            }
            p.closeSubpath()
        }
        func ticks(_ count: Int, _ from: CGFloat, _ to: CGFloat, gap: Bool = false) {
            for i in 0..<count {
                let a = Double(i) / Double(count) * 2 * .pi
                if gap, abs(sin(a)) < 0.32 { continue }   // room for a long number
                p.move(to: at(a, from)); p.addLine(to: at(a, to))
            }
        }
        func ring(_ r: CGFloat) { p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }
        func arc(_ r: CGFloat, _ from: Double, _ to: Double) {
            p.move(to: at(from * .pi / 180, r)); p.addArc(center: c, radius: r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        }
        switch milestone.series {
        case .artists: star(4 + n, face * 0.8, face * (n < 3 ? 0.42 : 0.55), curved: n % 2 == 0)
        case .time: ticks([12, 24, 36, 48, 60, 72, 90][min(n, 6)], face * 0.68, face * (n % 2 == 0 ? 0.82 : 0.88), gap: true)
        case .songs:
            for i in 0...min(n + 1, 5) { let r = face * (0.84 - CGFloat(i) * 0.075); arc(r, -80, -10); arc(r, 100, 170) }
        case .albums: for i in 0...min(n, 4) { ring(face * (0.86 - CGFloat(i) * 0.06)) }
        case .completedAlbums: ring(face * 0.84); ticks(8 + n * 8, face * 0.7, face * 0.84)
        case .dedication: // petals
            let petals = 5 + n
            for i in 0..<petals {
                let a = Double(i) / Double(petals) * 2 * .pi - .pi / 2, w = .pi / Double(petals)
                p.move(to: at(a - w, face * 0.56)); p.addQuadCurve(to: at(a + w, face * 0.56), control: at(a, face * 1.05))
            }
        case .plays: star(8 + n * 2, face * 0.84, face * 0.68, curved: false)
        case .days: for i in 0..<12 where i < 4 + n * 2 { arc(face * 0.8, Double(i) * 30 - 88, Double(i) * 30 - 66) }; ring(face * 0.66)
        case .streak: for i in 0..<(6 + n * 4) { let a = Double(i) / Double(6 + n * 4) * 2 * .pi; let q = at(a, face * 0.77); p.addEllipse(in: CGRect(x: q.x - face * 0.05, y: q.y - face * 0.05, width: face * 0.1, height: face * 0.1)) }
        case .genres: for i in 0..<(3 + n) { let a = Double(i) / Double(3 + n) * 2 * .pi - .pi / 2; let q = at(a, face * 0.3), r = face * 0.52; p.addEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) }
        case .loops, .loopPasses:
            for i in 0...n { let r = face * (0.84 - CGFloat(i) * 0.08); arc(r, 30 + Double(i) * 25, 330 + Double(i) * 25) }
        }
        return p
    }
}

/// A badge with its date and what it counts, as in the collection.
struct MilestoneCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let state: MilestoneState
    var body: some View {
        VStack(spacing: 5) {
            MilestoneBadge(milestone: state.milestone, reached: state.reached, size: 104).accessibilityHidden(true)
            Group {
                if let d = state.reachedOn { Text(d.long.uppercased()) } else { Text("\(Int(state.fraction * 100)) %") }
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.7)
            Text(state.milestone.series.unit).font(.subheadline).lineLimit(2).multilineTextAlignment(.center)
            if !state.reached { ProgressView(value: state.fraction).tint(Theme.accent).frame(width: 74) }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.milestone.label + ", " + (state.reachedOn.map { "reached \($0.long)" } ?? "\(Int(state.fraction * 100)) percent done"))
        .accessibilityAddTraits(.isButton)
    }
}

extension LocalDate {
    /// "19 June" this year, "19 June 2025" before, in the iPhone's language.
    var long: String {
        var c = DateComponents(); (c.year, c.month, c.day) = (year, month, day)
        guard let d = Calendar(identifier: .gregorian).date(from: c) else { return description }
        let f = Date.FormatStyle.dateTime.day().month(.wide)
        return year == LocalDate.today().year ? d.formatted(f) : d.formatted(f.year())
    }
}
