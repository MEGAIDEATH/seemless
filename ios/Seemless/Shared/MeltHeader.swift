import SwiftUI
import SeemlessCore

extension UIImage {
    /// Width divided by height.
    var shape: CGFloat { size.height > 0 ? size.width / size.height : 1 }
}

/// The picture at the top of a page.
enum HeaderPicture: Hashable {
    case song(UUID?), covers([UUID]), mix(String), file(URL), remote(String?), given(UIImage)
}

/// The top of a page of a mix, a playlist, an album or an artist: the cover over the whole width in its own shape, under the status bar, and
/// on its lower part what belongs to it (`content`: the name, the buttons). With the effect on, the cover melts down behind them.
struct MeltHeader<Content: View>: View {
    @EnvironmentObject var library: LibraryModel
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var hSize
    @AppStorage(Melt.pagesKey) private var melts = true
    let picture: HeaderPicture
    /// A mix has one of its own: its planet going round.
    var clip: URL? = nil
    /// Width divided by height, where it is known already.
    var aspect: CGFloat? = nil
    /// The page's colour, into which the picture ends.
    let page: Color
    /// A softened stand-in, not the picture of what the page is about.
    var softened = false
    @ViewBuilder let content: () -> Content
    @State private var image: UIImage?
    @State private var visible = true
    @State private var width: CGFloat = 0

    var body: some View {
        let limit: CGFloat = hSize == .regular ? 560 : .infinity
        let w = width > 0 ? width : min(UIScreen.main.bounds.width, limit)
        // twice as tall as wide is a banner, not a cover
        let shape: CGFloat = aspect ?? (image?.shape ?? 1)
        let ratio: CGFloat = max(shape, 0.5)
        let hero = w / ratio
        // the name stands on the picture's lower edge, so nothing of a tall picture is cut
        let top = hero - 44
        let film: URL? = clip
        let still = !motion.policy(reduceMotion: reduceMotion, visible: true).allowsContinuous
        let moving = film != nil && visible && !still
        // a planet costs next to nothing, so only Reduce Motion stops it
        let planet: String? = visible && !reduceMotion && film == nil && !UITestSeed.isActive ? mix : nil
        content()
            .frame(maxWidth: .infinity)
            .padding(.top, max(top, 90))
            .background(alignment: .top) {
                ZStack(alignment: .top) {
                    if melts, !softened, MeltCanvas.isSupported, image != nil || moving || planet != nil {
                        MeltCanvas(image: image, clip: moving ? film : nil, planet: planet, hero: hero)
                            .overlay {
                                LinearGradient(stops: [.init(color: page.opacity(0), location: 0.45), .init(color: page.opacity(0.55), location: 0.78), .init(color: page, location: 1)], startPoint: .top, endPoint: .bottom)
                            }
                    } else {
                        plain(film: moving ? film : nil, planet: planet, hero: hero).frame(width: w, height: hero).clipped()
                            .overlay {
                                LinearGradient(stops: [.init(color: page.opacity(0), location: 0.45), .init(color: page.opacity(0.8), location: 0.82), .init(color: page, location: 1)], startPoint: .top, endPoint: .bottom)
                            }
                    }
                    // the clock and the buttons over the picture stay readable
                    if image != nil { LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom).frame(height: 110) }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipped()
            .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $0 } })
            .frame(maxWidth: limit).frame(maxWidth: .infinity)
            .onAppear { visible = true }.onDisappear { visible = false }
            .task(id: "\(picture.hashValue)#\(library.artworkRevision)") { image = await load() }
    }

    private var mix: String? { if case .mix(let id) = picture { return id }; return nil }

    @ViewBuilder private func plain(film: URL?, planet: String?, hero: CGFloat) -> some View {
        ZStack {
            page
            if let image {
                if softened { Image(uiImage: image).resizable().scaledToFill().blur(radius: 28).scaleEffect(1.3).opacity(0.9) }
                else { Image(uiImage: image).resizable().scaledToFill() }
            } else { Image(systemName: "music.note").font(.system(size: 90)).foregroundStyle(Theme.secondaryText) }
            if let film { MotionVideo(url: film) }
            // as tall as the cover itself: nothing is drawn out
            if let planet, !softened, MeltCanvas.isSupported { MeltCanvas(image: image, planet: planet, hero: hero) }
        }
    }

    @MainActor private func load() async -> UIImage? {
        switch picture {
        case .song(let id): return await song(id, 1200)
        case .covers(let ids):
            guard ids.count == 4 else { return await song(ids.first, 1200) }
            var l: [UIImage?] = []
            for i in ids { l.append(await song(i, 600)) }
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
            return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: f).image { c in
                for (n, i) in l.enumerated() {
                    let r = CGRect(x: CGFloat(n % 2) * 600, y: CGFloat(n / 2) * 600, width: 600, height: 600)
                    guard let i, i.size.width > 0, i.size.height > 0 else { UIColor.darkGray.setFill(); c.fill(r); continue }
                    let k = max(600 / i.size.width, 600 / i.size.height), s = CGSize(width: i.size.width * k, height: i.size.height * k)
                    c.cgContext.saveGState(); c.cgContext.clip(to: r)
                    i.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
                    c.cgContext.restoreGState()
                }
            }
        case .mix(let id): return await withCheckedContinuation { c in MixCoverCache.shared.load(id, place: .page) { c.resume(returning: $0) } }
        case .given(let i): return i
        case .file(let u): return await Task.detached(priority: .userInitiated) { ArtworkStore.decode(u, maxPixel: 1400) }.value
        case .remote(let s):
            guard let u = s.flatMap(URL.init(string:)) else { return nil }
            return await RemoteImages.shared.image(u, maxPixel: 1200)
        }
    }

    private func song(_ id: UUID?, _ px: Int) async -> UIImage? {
        guard let id, library.hasPicture(id) else { return nil }
        return await withCheckedContinuation { c in library.artworkStore.load(id, maxPixel: px) { c.resume(returning: $0) } }
    }
}
