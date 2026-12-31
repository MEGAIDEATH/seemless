import Combine
import SeemlessCore
import UIKit
import WidgetKit

/// Keeps the list and the covers of the Artwork widget. Looks at the library when albums or playlists changed and when
/// Seemless comes to the front, never behind the music; only covers that are missing are made.
final class WidgetCoverBridge {
    /// Where a cover comes from.
    enum Source: Equatable { case nothing, art([UUID]), mix(String) }
    struct Choice: Equatable { let cover: WidgetCover; let source: Source }

    private let library: LibraryModel
    private var bag: Set<AnyCancellable> = []
    private let work = DispatchQueue(label: "Seemless widget covers", qos: .utility)
    /// Used on `work` only.
    private var last: [WidgetCover]?
    private static let smallSide: CGFloat = 360, sharpSide: CGFloat = 1080, limit = 1500

    init(library: LibraryModel) {
        self.library = library
        guard #available(iOS 17.0, *), WidgetStore.container != nil else { return }
        library.$tracks.map { _ in () }.merge(with: library.$playlists.map { _ in () }, NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in () })
            .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.update() }.store(in: &bag)
    }

    @available(iOS 17.0, *)
    private func update() {
        guard UIApplication.shared.applicationState == .active else { return }
        let choices = Self.choices(library), store = library.artworkStore
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            let infos = (try? result.get()) ?? []
            let inUse = Set(infos.filter { $0.kind == WidgetKinds.artwork }.compactMap { $0.widgetConfigurationIntent(of: ChooseCoverIntent.self)?.cover?.id })
            self?.work.async { self?.make(choices, inUse: inUse, store: store) }
        }
    }

    /// Playlists first, then the albums by name. Main thread.
    static func choices(_ library: LibraryModel) -> [Choice] {
        let store = library.artworkStore
        func name(_ id: UUID) -> String { "\(id.uuidString)-\(store.revision(id))" }
        let playlists: [Choice] = library.playlists.map { p in
            let source: Source, file: String?
            if p.artworkId == nil, let mix = p.mix?.id {
                source = .mix(mix); file = "mix-" + mix.utf8.map { String(format: "%02x", $0) }.joined() + "-4.jpg"
            } else {
                let found = library.playlistArtwork(p)
                let ids = found.count == 4 ? found : Array(found.prefix(1))
                source = ids.isEmpty ? .nothing : .art(ids)
                file = ids.isEmpty ? nil : (ids.count == 1 ? name(ids[0]) : ids.map { String(name($0).suffix(16)) }.joined(separator: "_")) + ".jpg"
            }
            return Choice(cover: WidgetCover(id: "p:" + p.id.uuidString, title: p.name, subtitle: "Playlist", file: file), source: source)
        }
        let albums: [Choice] = library.index.albums.values.filter { !$0.isUnknownAlbum }
            .sorted { a, b in
                let o = a.title.localizedStandardCompare(b.title)
                return o != .orderedSame ? o == .orderedAscending : a.id.raw < b.id.raw
            }
            .map { a in
                let id = a.artworkTrackId
                return Choice(cover: WidgetCover(id: "a:" + a.id.raw, title: a.title, subtitle: a.artist, file: id.map { name($0) + ".jpg" }), source: id.map { .art([$0]) } ?? Source.nothing)
            }
        return Array((playlists + albums).prefix(limit))
    }

    private func make(_ choices: [Choice], inUse: Set<String>, store: ArtworkStore) {
        guard let folder = WidgetCovers.folder() else { return }
        let fm = FileManager.default
        let list = choices.map(\.cover)
        var changed = false
        if (last ?? WidgetCovers.load()) != list { changed = WidgetCovers.save(list) }
        last = list
        // those on the Home Screen come first
        let order = choices.filter { inUse.contains($0.cover.id) } + choices.filter { !inUse.contains($0.cover.id) }
        var keep: Set<String> = [WidgetCovers.listName]
        for c in choices { if let f = c.cover.file { keep.insert(f); if inUse.contains(c.cover.id) { keep.insert(WidgetCovers.sharpPrefix + f) } } }
        var shown = false
        for c in order {
            guard let f = c.cover.file else { continue }
            let used = inUse.contains(c.cover.id)
            if !used && !ResourceGovernor.shared.allowsUnseenWork { break }   // goes on the next time Seemless is open
            for (name, side) in [(f, Self.smallSide)] + (used ? [(WidgetCovers.sharpPrefix + f, Self.sharpSide)] : []) {
                let url = folder.appendingPathComponent(name)
                guard !fm.fileExists(atPath: url.path) else { continue }
                autoreleasepool {
                    if let data = Self.picture(c.source, side: side, store: store)?.jpegData(compressionQuality: 0.82), WidgetStore.write(data, to: url), used { shown = true }
                }
            }
        }
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(f) { try? fm.removeItem(at: folder.appendingPathComponent(f)) }
        if shown || (changed && !inUse.isEmpty) { WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.artwork) }
    }

    /// A square of at most `side` pixels: one cover, four covers side by side, or a mix's planet. Not on the main thread.
    static func picture(_ s: Source, side: CGFloat, store: ArtworkStore) -> UIImage? {
        let parts: [UIImage]
        switch s {
        case .nothing: return nil
        case .mix(let id):
            var made: UIImage?
            let done = DispatchSemaphore(value: 0)
            MixCoverCache.shared.load(id, place: .page) { made = $0; done.signal() }
            guard done.wait(timeout: .now() + 20) == .success, let made else { return nil }
            parts = [made]
        case .art(let ids):
            parts = ids.compactMap { ArtworkStore.decode(store.url($0), maxPixel: Int(ids.count == 1 ? side : side / 2)) }
            guard parts.count == ids.count else { return nil }
        }
        guard let first = parts.first else { return nil }
        let own: CGFloat = parts.count == 1 ? min(side, max(first.size.width, first.size.height)) : side
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: own, height: own), format: format).image { c in
            let cell: CGFloat = parts.count == 4 ? own / 2 : own
            for (n, p) in parts.enumerated() {
                let place = CGRect(x: CGFloat(n % 2) * cell, y: CGFloat(n / 2) * cell, width: cell, height: cell)
                let k: CGFloat = max(cell / p.size.width, cell / p.size.height)
                let w: CGFloat = p.size.width * k, h: CGFloat = p.size.height * k
                c.cgContext.saveGState(); c.cgContext.clip(to: place)
                p.draw(in: CGRect(x: place.midX - w / 2, y: place.midY - h / 2, width: w, height: h))
                c.cgContext.restoreGState()
            }
        }
    }
}
