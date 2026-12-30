import SwiftUI
import SeemlessCore

/// Pictures of `MixCoverArt`, drawn once off the main thread and kept.
final class MixCoverCache {
    static let shared = MixCoverCache()
    private let cache = NSCache<NSString, UIImage>()
    private let colors = NSCache<NSString, UIColor>()
    private let queue = DispatchQueue(label: "Seemless mix covers", qos: .userInitiated)

    private static func pixels(_ id: String) -> Int { if case .season = MixCoverArt.look(id) { return 720 }; return 360 }

    func cached(_ id: String) -> UIImage? { cache.object(forKey: id as NSString) }
    func load(_ id: String, done: @escaping (UIImage) -> Void) {
        if let i = cached(id) { done(i); return }
        queue.async { [cache] in
            if let i = cache.object(forKey: id as NSString) { DispatchQueue.main.async { done(i) }; return }
            guard let i = Self.draw(id, Self.pixels(id)) else { return }
            cache.setObject(i, forKey: id as NSString)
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
    private static func draw(_ id: String, _ n: Int) -> UIImage? {
        let data = Data(MixCoverArt.render(id, size: n)) as CFData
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
                if let i = image ?? MixCoverCache.shared.cached(id) { Image(uiImage: i).resizable().interpolation(.high).frame(width: s, height: s) }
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

    private func load() { let wanted = id; MixCoverCache.shared.load(id) { if wanted == id { image = $0 } } }

    @ViewBuilder private func words(_ s: CGFloat) -> some View {
        if case .season = MixCoverArt.look(id), light == "Mix" {
            brand(s, caps: true).frame(maxWidth: .infinity, alignment: .trailing).padding(s * 0.055)
            Text("SONGS\nOF THE\n\(bold.uppercased())").font(.system(size: s * 0.088, weight: .bold, design: .rounded)).tracking(s * 0.013).lineSpacing(s * 0.004)
                .foregroundStyle(.white).shadow(color: .black.opacity(0.18), radius: s * 0.012)
                .frame(width: s, height: s, alignment: .bottomLeading).padding(.leading, s * 0.075).padding(.bottom, s * 0.09)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                brand(s, caps: false).padding(.bottom, s * 0.05)
                Text(bold).font(.system(size: s * 0.135, weight: .bold)).lineLimit(2).minimumScaleFactor(0.5)
                if !light.isEmpty { Text(light).font(.system(size: s * 0.135, weight: .light)).lineLimit(1).minimumScaleFactor(0.5) }
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.22), radius: s * 0.02)
            .padding(.horizontal, s * 0.085).padding(.top, s * 0.08)
            .frame(width: s, alignment: .leading)
        }
    }

    private func brand(_ s: CGFloat, caps: Bool) -> some View {
        HStack(spacing: s * 0.018) {
            Image(systemName: "infinity").font(.system(size: s * 0.05, weight: .bold))
            Text(caps ? "SEEMLESS" : "Seemless").font(.system(size: s * 0.058, weight: .semibold)).tracking(caps ? s * 0.004 : 0)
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
            MixCover(mix, size: size, corner: 12)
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

/// Adds the mix to the playlists, where it keeps updating, or opens it there.
struct SaveMixButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var collections: PersonalCollections
    let id: String
    var body: some View {
        let saved = collections.savedPlaylist(id)
        VStack(spacing: 4) {
            Button { if saved == nil { collections.save(id) } } label: {
                Label(saved == nil ? "Add to Playlists" : "In Your Playlists", systemImage: saved == nil ? "plus" : "checkmark")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 38).background(Capsule().fill(Theme.surface)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain).accessibilityIdentifier("mix.save")
            Text(saved == nil ? "It keeps updating there." : "It updates together with this mix.").font(.caption).foregroundStyle(Theme.secondaryText)
        }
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

/// The mixes on show, side by side.
struct MixShelfRow: View {
    @EnvironmentObject var collections: PersonalCollections
    var size: CGFloat = 150
    var prefix = "mix"
    /// Set where a list row would add a second chevron to a link of its own.
    var open: ((String) -> Void)? = nil
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(collections.shelf) { m in
                    Group {
                        if let open { Button { open(m.id) } label: { MixCard(mix: m, size: size) } }
                        else { NavigationLink { MixPage(id: m.id) } label: { MixCard(mix: m, size: size) } }
                    }
                    .buttonStyle(.plain).contextMenu { MixMenu(mix: m) }.accessibilityIdentifier("\(prefix).\(m.id)")
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: size + 48)
    }
}
