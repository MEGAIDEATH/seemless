import SwiftUI
import SeemlessCore

/// Pictures of `MixCoverArt`, drawn once off the main thread and kept, also on disk: a world takes a moment to work out, and
/// that is not to happen again at every start.
final class MixCoverCache {
    static let shared = MixCoverCache()
    private let cache = NSCache<NSString, UIImage>()
    private let colors = NSCache<NSString, UIColor>()
    private let queue = DispatchQueue(label: "Seemless mix covers", qos: .userInitiated)
    /// Another number when the drawing changes. iOS may empty this folder; the pictures are then drawn again.
    private static let folder: URL? = {
        guard let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("MixWorlds-4", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    #if DEBUG
    private static let pixels = 480
    #else
    private static let pixels = 720
    #endif

    private static func key(_ id: String, _ place: MixCoverArt.Place) -> String { id + "#" + place.rawValue }

    func cached(_ id: String, _ place: MixCoverArt.Place) -> UIImage? { cache.object(forKey: Self.key(id, place) as NSString) }
    func load(_ id: String, place: MixCoverArt.Place, done: @escaping (UIImage) -> Void) {
        let key = Self.key(id, place)
        if let i = cached(id, place) { done(i); return }
        queue.async { [cache] in
            if let i = cache.object(forKey: key as NSString) { DispatchQueue.main.async { done(i) }; return }
            let file = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { Self.folder?.appendingPathComponent($0 + ".jpg") }
            let kept = file.flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
            guard let i = kept ?? Self.draw(id, Self.pixels, place) else { return }
            if kept == nil, let file { try? i.jpegData(compressionQuality: 0.93)?.write(to: file, options: .atomic) }
            cache.setObject(i, forKey: key as NSString)
            DispatchQueue.main.async { done(i) }
        }
    }
    /// The cover's average colour, for the page around it.
    static func color(_ id: String) -> UIColor {
        if let c = shared.colors.object(forKey: id as NSString) { return c }
        let c = average(id)
        shared.colors.setObject(c, forKey: id as NSString)
        return c
    }
    private static func average(_ id: String) -> UIColor {
        let p = MixCoverArt.render(id, size: 12), n = Double(p.count / 4)
        var c = (0.0, 0.0, 0.0)
        for k in stride(from: 0, to: p.count, by: 4) { c.0 += Double(p[k]); c.1 += Double(p[k + 1]); c.2 += Double(p[k + 2]) }
        return UIColor(red: c.0 / n / 255, green: c.1 / n / 255, blue: c.2 / n / 255, alpha: 1)
    }
    private static func draw(_ id: String, _ n: Int, _ place: MixCoverArt.Place) -> UIImage? {
        let data = Data(MixCoverArt.render(id, size: n, place: place)) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * n, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A mix's cover: its own picture with Seemless's name, and the mix's name large and light. Without `size` it fills
/// the width it is given.
struct MixCover: View {
    let id: String
    let bold: String
    var light = ""
    var size: CGFloat? = nil
    var corner: CGFloat = 12
    /// Only the picture, where the name is written elsewhere.
    var plain = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { g in
            let s = g.size.width
            ZStack(alignment: .topLeading) {
                Color(uiColor: MixCoverCache.color(id))
                if let i = image ?? MixCoverCache.shared.cached(id, place) { Image(uiImage: i).resizable().interpolation(.high).frame(width: s, height: s) }
                if !plain {
                    // the light covers need a little shade behind the name
                    LinearGradient(colors: [.black.opacity(0.26), .clear], startPoint: .topLeading, endPoint: .center)
                    words(s)
                }
            }
            .frame(width: s, height: s)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .onAppear { load() }
        .onChange(of: id) { _ in image = nil; load() }
        .accessibilityHidden(true)
    }

    /// A name of two lines leaves less room for the world; without a name it stands in the middle.
    private var place: MixCoverArt.Place {
        if plain { return .page }
        let wide = (bold as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 135, weight: .bold)]).width
        return wide > 830 ? .longName : .cover
    }
    private func load() { let wanted = id; MixCoverCache.shared.load(id, place: place) { if wanted == id { image = $0 } } }

    private func words(_ s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            brand(s).padding(.bottom, s * 0.05)
            Text(bold).font(.system(size: s * 0.135, weight: .bold)).lineLimit(2).minimumScaleFactor(0.5)
            if !light.isEmpty { Text(light).font(.system(size: s * 0.135, weight: .light)).lineLimit(1).minimumScaleFactor(0.5) }
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.22), radius: s * 0.02)
        .padding(.horizontal, s * 0.085).padding(.top, s * 0.08)
        .frame(width: s, alignment: .leading)
    }

    private func brand(_ s: CGFloat) -> some View {
        HStack(spacing: s * 0.018) {
            Image(systemName: "infinity").font(.system(size: s * 0.05, weight: .bold))
            Text("Seemless").font(.system(size: s * 0.058, weight: .semibold))
        }
        .foregroundStyle(.white)
    }
}

extension MixCover {
    init(_ m: PersonalCollections.MixItem, size: CGFloat? = nil, corner: CGFloat = 12) { self.init(id: m.id, bold: m.bold, light: m.light, size: size, corner: corner) }
}

/// The shadow under a large cover. It belongs to a plain shape, so it is not worked out again from the picture and
/// the words whenever something on the page moves.
struct CoverShadow: UIViewRepresentable {
    let corner: CGFloat
    final class Shape: UIView {
        var corner: CGFloat = 0
        override func layoutSubviews() {
            super.layoutSubviews()
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: corner).cgPath
        }
    }
    func makeUIView(context: Context) -> Shape {
        let v = Shape(); v.corner = corner; v.isUserInteractionEnabled = false; v.backgroundColor = .clear
        v.layer.shadowColor = UIColor.black.cgColor; v.layer.shadowOpacity = 0.25; v.layer.shadowRadius = 14; v.layer.shadowOffset = CGSize(width: 0, height: 8)
        return v
    }
    func updateUIView(_ v: Shape, context: Context) { v.corner = corner; v.setNeedsLayout() }
}

/// The page of a mix, whichever kind it is.
struct MixPage: View {
    let id: String
    var body: some View { if id.hasPrefix(SeemlessMix.rotation) { RotationView(id: id) } else { MixDetailView(mixId: id) } }
}

/// A mix as a card in a row or grid.
struct MixCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let mix: PersonalCollections.MixItem
    var size: CGFloat? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MixCover(mix, size: size, corner: 12).zoomCover(12)
            Text(mix.title).font(.subheadline.weight(.medium)).lineLimit(1)
            Text("\(mix.count) songs").font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mix.title), \(mix.count) songs")
        .accessibilityAddTraits(.isButton)
    }
}

struct MixMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    @EnvironmentObject var collections: PersonalCollections
    let mix: PersonalCollections.MixItem
    var body: some View {
        let ts = mix.trackIds.compactMap { library.track($0) }
        Button { player.play(ts, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play") }.disabled(ts.isEmpty)
        Button { player.play(ts, startAt: Int.random(in: 0..<ts.count), shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }.disabled(ts.isEmpty)
        Button { player.addToQueue(mix.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { collections.renew(mix.id) } label: { Label("Update Now", systemImage: "arrow.clockwise") }
        if collections.savedPlaylist(mix.id) == nil { Button { collections.save(mix.id) } label: { Label("Add to Playlists", systemImage: "plus") } }
        if mix.id != SeemlessMix.rotation { Button(role: .destructive) { mixes.remove(mix.id) } label: { Label("Remove Mix", systemImage: "trash") } }
    }
}

/// The top of a mix's page: its cover over the whole width, its name, a line about it and Play. The same picture, as large, as
/// the page of the playlist it becomes when it is added.
struct MixHeader<Below: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let id: String, title: String, about: String
    let tracks: [Track]
    @EnvironmentObject var player: PlayerController
    @ViewBuilder let below: () -> Below

    static func page(_ id: String) -> Color { Color(AccentExtraction.page(MixCoverCache.color(id), dark: Theme.isDark)) }

    var body: some View {
        MeltHeader(picture: .mix(id), aspect: 1, page: Self.page(id)) {
            VStack(spacing: 10) {
                Text(title).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("mix.title")
                PlayShuffleButtons(tint: ThemeState.shared.readable(MixCoverCache.color(id)), play: { player.play(tracks, startAt: 0, shuffle: false) },
                                   shuffle: { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } })
                    .disabled(tracks.isEmpty)
                if !about.isEmpty { Text(about).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center) }
                below()
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
    }
}

extension View {
    /// A page whose picture reaches under the status bar and whose background has the picture's colour.
    func pictureOnTop(_ page: Color) -> some View {
        background(page.ignoresSafeArea()).ignoresSafeArea(edges: .top).toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// A button of the navigation bar over a picture.
struct BarCircle: View {
    var symbol = "ellipsis"
    var body: some View { Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.45))) }
}

/// The mixes on show, side by side.
struct MixShelfRow: View {
    @EnvironmentObject var collections: PersonalCollections
    var size: CGFloat = 240
    var prefix = "mix"
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(collections.shelf) { m in
                    ZoomLink { MixPage(id: m.id) } label: { MixCard(mix: m, size: size) }
                    .buttonStyle(.plain).contextMenu { MixMenu(mix: m) }.accessibilityIdentifier("\(prefix).\(m.id)")
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: size + 48)
    }
}
