import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// The covers and numbers of the Library page's tiles. Worked out when the library changes, not every time the page is drawn.
struct LibraryTileContent: Equatable {
    var covers: [HomeItem: [UUID]] = [:]
    var counts: [HomeItem: Int] = [:]

    struct Key: Equatable { let generation: Int, playlists: Int, loops: Int, first: [UUID] }

    static func make(index: LibraryIndex, tracks: [Track], loops: [SavedLoop], playlists: [UUID], playlistCount: Int) -> LibraryTileContent {
        var c = LibraryTileContent()
        let withCover = tracks.filter(\.hasArtwork)
        let albums = index.albums.values.filter { $0.artworkTrackId != nil }.sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.id.raw < $1.id.raw }
        let artists = index.artists.values.filter { $0.artworkTrackId != nil }.sorted { $0.playCount != $1.playCount ? $0.playCount > $1.playCount : $0.id.raw < $1.id.raw }
        let played = withCover.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        let genres = Set(tracks.compactMap { TextKey.genre($0.genre) })
        var looped = Set<UUID>()
        for l in loops { looped.insert(l.trackId) }
        c.covers[.playlists] = playlists
        c.covers[.albums] = albums.prefix(12).compactMap(\.artworkTrackId)
        c.covers[.artists] = artists.prefix(12).compactMap(\.artworkTrackId)
        c.covers[.songs] = played.prefix(12).map(\.id)
        c.covers[.favorites] = withCover.filter(\.favorite).suffix(12).reversed().map(\.id)
        c.covers[.genres] = withCover.filter { $0.genre != nil }.prefix(12).map(\.id)
        c.covers[.savedLoops] = withCover.filter { looped.contains($0.id) }.prefix(12).map(\.id)
        c.counts = [.playlists: playlistCount, .albums: index.albums.count, .artists: index.artists.count, .songs: tracks.count,
                    .favorites: tracks.filter(\.favorite).count, .genres: genres.count, .savedLoops: loops.count]
        return c
    }

    func words(_ i: HomeItem) -> String {
        let n = counts[i] ?? 0
        let one: String
        switch i {
        case .playlists: one = "playlist"; case .albums: one = "album"; case .artists: one = "artist"
        case .songs, .favorites: one = "song"; case .genres: one = "genre"; case .savedLoops: one = "loop"
        }
        return "\(n) \(one)\(n == 1 ? "" : "s")"
    }
}

/// Two columns; a wide tile takes both. A small tile that has no neighbour leaves the place beside it free.
struct TileLayout: Layout {
    var spacing: CGFloat = 12
    var small: CGFloat = 158
    var wide: CGFloat = 136

    struct Wide: LayoutValueKey { static let defaultValue = false }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let half = max((width - spacing) / 2, 0)
        var out: [CGRect] = [], y: CGFloat = 0, second = false
        for s in subviews {
            if s[Wide.self] {
                if second { y += small + spacing; second = false }
                out.append(CGRect(x: 0, y: y, width: width, height: wide))
                y += wide + spacing
            } else {
                out.append(CGRect(x: second ? half + spacing : 0, y: y, width: half, height: small))
                if second { y += small + spacing }
                second.toggle()
            }
        }
        if second { y += small + spacing }
        return (out, max(y - spacing, 0))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 360
        return CGSize(width: w, height: frames(w, subviews).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, f) in zip(subviews, frames(bounds.width, subviews).frames) {
            s.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }
}

/// A section of the Library: its colour, its picture, its name and how much is in it.
struct LibraryTileView: View {
    let item: HomeItem
    let tile: LibraryTile
    let content: LibraryTileContent
    var corner: CGFloat = 22

    var body: some View {
        let ink = Color(hex: tile.color)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [ink.mix(.white, 0.12), ink.mix(.black, 0.38)], startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { g in
                TilePicture(item: item, tile: tile, covers: content.covers[item] ?? [], size: g.size)
                    .frame(width: g.size.width, height: g.size.height)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.title3.weight(.bold))
                Text(content.words(item)).font(.subheadline).opacity(0.88)
            }
            .lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(.white).shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            .padding(.horizontal, 16).padding(.bottom, 13)
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(content.words(item))")
    }
}

private struct TilePicture: View {
    let item: HomeItem
    let tile: LibraryTile
    let covers: [UUID]
    let size: CGSize

    var body: some View {
        switch tile.picture {
        case .own: drawing
        case .cover: if let c = covers.first { cover(c) } else { sign }
        case .record: if let c = covers.first { record(c) } else { sign }
        case .wall: if covers.isEmpty { sign } else { wall }
        case .planet: planet
        }
    }

    private var ink: Color { Color(hex: tile.color) }
    private func art(_ id: UUID, _ side: CGFloat, _ corner: CGFloat = 8) -> some View { ArtworkImage(trackId: id, size: side, corner: corner) }

    @ViewBuilder private var drawing: some View {
        switch item {
        case .playlists: if covers.isEmpty { sign } else { fan }
        case .albums: if covers.isEmpty { sign } else { stack }
        case .artists: if covers.isEmpty { sign } else { faces }
        case .songs: wave
        case .favorites: heart
        case .genres, .savedLoops: sign
        }
    }

    private var sign: some View {
        Image(systemName: item.icon).font(.system(size: 50, weight: .medium)).foregroundStyle(.white.opacity(0.9))
            .padding(.top, 14).padding(.trailing, 18)
            .frame(width: size.width, height: size.height, alignment: .topTrailing)
    }

    private var fan: some View {
        let side: CGFloat = tile.wide ? 92 : 62
        let x: CGFloat = tile.wide ? size.width - 104 : size.width / 2
        let y: CGFloat = tile.wide ? size.height / 2 : 56
        let shown = Array(covers.prefix(3).enumerated()).reversed()
        return ZStack {
            ForEach(Array(shown), id: \.element) { i, id in
                let side1: CGFloat = i == 0 ? 0 : (i == 1 ? -1 : 1)
                art(id, side).shadow(color: .black.opacity(0.4), radius: 8, y: 5)
                    .scaleEffect(i == 0 ? 1 : 0.86).rotationEffect(.degrees(Double(side1) * 11)).offset(x: side1 * 0.42 * side)
            }
        }
        .position(x: x, y: y)
    }

    private var stack: some View {
        let shown = Array(Array(covers.prefix(3)).reversed().enumerated())
        let x: CGFloat = tile.wide ? size.width - 150 : 18
        return ZStack(alignment: .topLeading) {
            ForEach(shown, id: \.element) { i, id in
                let k = CGFloat(i + 3 - shown.count)
                art(id, 78).shadow(color: .black.opacity(0.35), radius: 7, y: 4)
                    .scaleEffect(0.84 + 0.08 * k, anchor: .leading).offset(x: x + 24 * k, y: (tile.wide ? 24 : 12) + 4 * k)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private var faces: some View {
        let shown = Array(covers.prefix(3).enumerated())
        let x: CGFloat = tile.wide ? size.width - 164 : 14
        return ZStack(alignment: .topLeading) {
            ForEach(shown, id: \.element) { i, id in
                art(id, 60, 30).padding(3).background(Circle().fill(ink.mix(.white, 0.18)))
                    .offset(x: x + 38 * CGFloat(i), y: tile.wide ? 35 : 18)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private var wave: some View {
        WaveBars().fill(.white.opacity(0.92))
            .padding(.leading, tile.wide ? size.width * 0.38 - 16 : 16).padding(.trailing, 16)
            .padding(.top, tile.wide ? 22 : 14).padding(.bottom, tile.wide ? 22 : 66)
    }

    private var heart: some View {
        let side: CGFloat = tile.wide ? 108 : 92
        return ZStack {
            if let c = covers.first { art(c, side, 0) } else { Color.white.opacity(0.92) }
        }
        .frame(width: side, height: side)
        .mask { Image(systemName: "heart.fill").resizable().scaledToFit() }
        .shadow(color: .black.opacity(0.4), radius: 7, y: 5)
        .padding(.top, tile.wide ? 14 : 10).padding(.trailing, tile.wide ? 28 : 12)
        .frame(width: size.width, height: size.height, alignment: .topTrailing)
    }

    private func cover(_ id: UUID) -> some View {
        art(id, max(size.width, size.height), 0).frame(width: size.width, height: size.height).clipped()
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: ink.mix(.black, 0.25), location: 1)], startPoint: .top, endPoint: .bottom) }
    }

    private func record(_ id: UUID) -> some View {
        let side: CGFloat = tile.wide ? size.height - 24 : size.height - 58
        return ZStack {
            Circle().fill(Color(hex: 0x141416))
            ForEach(0..<6, id: \.self) { i in
                Circle().strokeBorder(.white.opacity(0.09), lineWidth: 1).padding(side * (0.03 + 0.04 * CGFloat(i)))
            }
            art(id, side * 0.42, side * 0.21)
        }
        .frame(width: side, height: side).shadow(color: .black.opacity(0.4), radius: 9, y: 6)
        .padding(.top, 12).padding(.trailing, 14)
        .frame(width: size.width, height: size.height, alignment: .topTrailing)
    }

    private var wall: some View {
        let cell: CGFloat = 53
        return VStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { column in art(covers[(row * 4 + column) % covers.count], cell, 6) }
                }
            }
        }
        .rotationEffect(.degrees(-12))
        .offset(x: 24, y: -34)
        .frame(width: size.width, height: size.height, alignment: .topTrailing)
        .mask { LinearGradient(stops: [.init(color: .black, location: 0.4), .init(color: .clear, location: 0.95)], startPoint: .topTrailing, endPoint: .bottomLeading) }
    }

    private var planet: some View {
        let side: CGFloat = tile.wide ? size.height * 1.7 : max(size.width, size.height) * 1.15
        return MixCover(id: item.planet, bold: "", size: side, corner: 0, plain: true)
            .mask {
                if tile.wide { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.35)], startPoint: .leading, endPoint: .trailing) } else { Color.black }
            }
            .position(x: tile.wide ? size.width - side / 2 : size.width / 2, y: tile.wide ? size.height / 2 + side * 0.07 : size.height * 0.52)
            .overlay { LinearGradient(colors: [.clear, ink.opacity(0.6)], startPoint: .center, endPoint: .bottom) }
    }
}

/// Songs' own drawing: the bars of a song.
private struct WaveBars: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let n = 34, step = r.width / CGFloat(n), w = max(step * 0.55, 1)
        for i in 0..<n {
            let t = Double(i)
            let a: Double = abs(sin(t * 0.55) * cos(t * 0.21 + 0.4))
            let h: CGFloat = r.height * CGFloat(0.18 + 0.78 * a)
            p.addRoundedRect(in: CGRect(x: r.minX + step * CGFloat(i), y: r.midY - h / 2, width: w, height: h), cornerSize: CGSize(width: w / 2, height: w / 2))
        }
        return p
    }
}

extension HomeItem {
    /// The mix whose planet the section can wear.
    var planet: String {
        switch self {
        case .playlists: return SeemlessMix.rotation; case .albums: return SeemlessMix.chill.rawValue; case .artists: return "daily"
        case .songs: return SeemlessMix.newMusic.rawValue; case .favorites: return SeemlessMix.favorites.rawValue
        case .genres: return SeemlessMix.energy.rawValue; case .savedLoops: return SeemlessMix.lateNight.rawValue
        }
    }
}

/// Organize: hold and drag a tile to move it, tap it for its picture and colour, the arrows make it small or wide.
struct TileOrganizer: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let content: LibraryTileContent
    @Binding var selected: HomeItem?
    @State private var dragged: HomeItem?

    private var missing: [HomeItem] { HomeItem.allCases.filter { !library.settings.homeItems.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Hold and drag a tile to move it. Tap it for its picture and colour. The arrows change its size.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            TileLayout {
                ForEach(library.settings.homeItems, id: \.self) { item in
                    tile(item).layoutValue(key: TileLayout.Wide.self, value: library.settings.tile(item).wide)
                }
            }
            // let go between two tiles: the tile stays where it is, instead of flying back
            .onDrop(of: [.text], delegate: TileDrop(item: nil, dragged: $dragged, move: move))
            if !missing.isEmpty { more }
        }
        .padding(.horizontal, 16).padding(.top, 4)
    }

    private func move(_ a: HomeItem, _ b: HomeItem) { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { library.settings.moveSection(a, to: b) } }

    private func tile(_ item: HomeItem) -> some View {
        let look = library.settings.tile(item)
        return Button { selected = selected == item ? nil : item } label: { LibraryTileView(item: item, tile: look, content: content) }
            .buttonStyle(.plain)
            .accessibilityHint("Shows its picture and colour").accessibilityIdentifier("tile.\(item.rawValue)")
            .overlay {
                if selected == item { RoundedRectangle(cornerRadius: 25, style: .continuous).strokeBorder(Theme.accent, lineWidth: 3).padding(-5) }
            }
            .modifier(Jiggle(late: Double(HomeItem.allCases.firstIndex(of: item) ?? 0) * 0.05))
            .onDrag { dragged = item; return NSItemProvider(object: item.title as NSString) }
            .onDrop(of: [.text], delegate: TileDrop(item: item, dragged: $dragged, move: move))
            .overlay(alignment: .topLeading) {
                badge("minus", .red, "Remove \(item.title)", "homeEditor.remove.\(item.rawValue)") {
                    if selected == item { selected = nil }
                    library.settings.homeItems.removeAll { $0 == item }
                }
                .offset(x: -14, y: -14)
            }
            .overlay(alignment: .bottomTrailing) {
                badge(look.wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", .black.opacity(0.66),
                      "Make \(item.title) \(look.wide ? "Small" : "Wide")", "tile.size.\(item.rawValue)") {
                    library.settings.changeTile(item) { $0.wide.toggle() }
                }
                .offset(x: 6, y: 6)
            }
    }

    private func badge(_ icon: String, _ color: Color, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { action() } } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(Circle().fill(color)).shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private var more: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
            ForEach(missing, id: \.self) { item in
                Button { withAnimation { library.settings.homeItems.append(item) } } label: {
                    Label(item.title, systemImage: "plus").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 44).background(Capsule().fill(Theme.accent.opacity(0.14)))
                }
                .buttonStyle(.plain).accessibilityLabel("Add \(item.title)").accessibilityIdentifier("homeEditor.add.\(item.rawValue)")
            }
        }
    }
}

private struct TileDrop: DropDelegate {
    let item: HomeItem?
    @Binding var dragged: HomeItem?
    let move: (HomeItem, HomeItem) -> Void
    func dropEntered(info: DropInfo) { if let d = dragged, let item, d != item { move(d, item) } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { let ours = dragged != nil; dragged = nil; return ours }
}

/// The little shake of things that can be moved. Not with Reduce Motion or Low Power Mode.
private struct Jiggle: ViewModifier {
    let late: Double
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var on = false
    private var quiet: Bool { still || ProcessInfo.processInfo.isLowPowerModeEnabled || UITestSeed.isActive }
    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(quiet ? 0 : (on ? 0.55 : -0.55)))
            .onAppear { if !quiet { withAnimation(.easeInOut(duration: 0.16).repeatForever(autoreverses: true).delay(late)) { on = true } } }
    }
}

/// Picture, colour and place of the tile that was tapped.
struct TilePanel: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let content: LibraryTileContent
    let item: HomeItem
    let close: () -> Void

    private func step(_ by: Int) {
        let l = library.settings.homeItems
        guard let i = l.firstIndex(of: item), l.indices.contains(i + by) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { library.settings.moveSection(item, to: l[i + by]) }
    }

    var body: some View {
        let look = library.settings.tile(item)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(item.title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                button("arrow.up", "Move \(item.title) Earlier", "tile.earlier") { step(-1) }.disabled(library.settings.homeItems.first == item)
                button("arrow.down", "Move \(item.title) Later", "tile.later") { step(1) }.disabled(library.settings.homeItems.last == item)
                button("xmark", "Close", "tile.close", close)
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) { ForEach(LibraryTile.Picture.allCases, id: \.self) { p in picture(p, look) } }.padding(.horizontal, 20).padding(.vertical, 7)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(colors, id: \.self) { c in color(c, look) } }.padding(.horizontal, 16)
            }
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.card.ignoresSafeArea())
    }

    private var colors: [Int] { let own = item.firstTile.color; return [own] + LibraryTile.colors.filter { $0 != own } }

    private func button(_ icon: String, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func picture(_ p: LibraryTile.Picture, _ look: LibraryTile) -> some View {
        let on = look.picture == p
        return Button { library.settings.changeTile(item) { $0.picture = p } } label: {
            LibraryTileView(item: item, tile: LibraryTile(picture: p, color: look.color), content: content, corner: 28)
                .frame(width: 176, height: 148).scaleEffect(0.5).frame(width: 88, height: 74)
                .overlay { if on { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.accent, lineWidth: 3).padding(-5) } }
        }
        .buttonStyle(.plain).accessibilityElement(children: .ignore).accessibilityLabel(p.label)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityIdentifier("tile.picture.\(p.rawValue)")
    }

    private func color(_ c: Int, _ look: LibraryTile) -> some View {
        let on = look.color == c
        return Button { library.settings.changeTile(item) { $0.color = c } } label: {
            Circle().fill(Color(hex: c)).frame(width: 30, height: 30)
                .overlay { if on { Circle().strokeBorder(Theme.accent, lineWidth: 3).padding(-6) } }
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Self.names[c] ?? "Colour")
        .accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("tile.color.\(String(c, radix: 16))")
    }
    private static let names: [Int: String] = [0x8A5BD6: "Violet", 0x1A7F93: "Teal", 0xD95F1E: "Orange", 0xD4358A: "Pink", 0xE0304F: "Red", 0x3A6AD0: "Blue",
                                               0x2F9A63: "Green", 0xC9942A: "Gold", 0x4A4F63: "Slate", 0x4E8A40: "Leaf Green", 0x4A5BB5: "Indigo"]
}

extension View {
    /// The page behind stays usable while the panel is open, where iOS can do that (16.4).
    @ViewBuilder func tilePanelSheet() -> some View {
        if #available(iOS 16.4, *) { self.presentationDetents([.height(250)]).presentationDragIndicator(.hidden).presentationBackgroundInteraction(.enabled) }
        else { self.presentationDetents([.height(250)]) }
    }
}
