import SwiftUI
import UIKit
import SeemlessCore

/// Gets the pictures of songs that have none from the internet, one lookup per album: by Apple's number of the song
/// where it is known, else by artist and album in Apple's catalogue, else (when Online Artwork is on) in the Cover Art
/// Archive. Only names and Apple's numbers are sent. This takes the place of sending pictures through the sync folder.
final class ArtworkFinder: ObservableObject {
    struct Progress: Equatable { var done: Int, total: Int, found: Int }
    @Published private(set) var progress: Progress?
    /// What the last look brought, in words.
    @Published private(set) var result: String?
    /// While this says yes, found pictures wait: a sync must not see the library change under it.
    var isBusy: () -> Bool = { false }

    private unowned let library: LibraryModel
    private var work: Task<Void, Never>?
    private let file: URL
    /// Albums nobody knew, and when they were asked for: not asked again by itself for two weeks.
    private var unknown: [String: Date]

    init(library: LibraryModel) {
        self.library = library
        file = library.store.directory.appendingPathComponent("artwork-not-found.json")
        unknown = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.seemless.decode([String: Date].self, from: $0) } ?? [:]
    }

    /// After a sync. Not with Battery Saver.
    func lookByItself() { if !library.settings.batterySaver { look(again: false) } }

    func stop() { work?.cancel(); work = nil; progress = nil }

    /// `again`: also asks for what was not found lately.
    func look(again: Bool = true) {
        guard work == nil else { return }
        work = Task { @MainActor [weak self] in
            await self?.run(again: again)
            if !Task.isCancelled { self?.work = nil; self?.progress = nil }
        }
    }

    @MainActor private func run(again: Bool) async {
        let tracks = library.tracks, folder = library.store.artworkDirectory
        // a song may say it has a picture that never arrived
        let all = await Task.detached(priority: .utility) {
            let there = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            return MissingArtwork.list(tracks) { $0.hasArtwork && there.contains("\($0.id.uuidString).img") }
        }.value
        let limit = Date().addingTimeInterval(-14 * 86_400)
        let wanted = again ? all : all.filter { (unknown[$0.key] ?? .distantPast) < limit }
        guard !wanted.isEmpty else { if again { result = "Every song has its picture." }; return }
        guard !BatterySaver.isOn else { if again { result = "Battery Saver is on, so nothing is downloaded." }; return }
        result = nil
        progress = Progress(done: 0, total: wanted.count, found: 0)

        // the numbers known already are asked for together
        var byNumber: [Int: String] = [:], problem: String?
        let ids = wanted.filter { $0.sibling == nil }.compactMap(\.catalogueId)
        if !ids.isEmpty, let l = try? await Catalogue.shared.tracks.tracks(ids: ids) { for i in l { if let n = i.trackId, let u = i.artwork(pixels: 600) { byNumber[n] = u } } }

        var ready: [(MissingArtwork, Data)] = [], songs = 0, failures = 0
        for m in wanted {
            if Task.isCancelled { return }
            var picture: Data?
            if let s = m.sibling { picture = try? Data(contentsOf: library.store.artworkURL(for: s)) }
            else {
                do {
                    var address = m.catalogueId.flatMap { byNumber[$0] }
                    if address == nil {
                        if let album = m.album { address = try await Catalogue.shared.albums.find(title: album, artist: m.artist)?.artwork(pixels: 600) }
                        // a single, or an album under another name: the song itself knows
                        if address == nil {
                            var i = CatalogueItem(kind: .track, name: m.title); i.artist = m.artist; i.durationMs = m.durationMs
                            address = try await Catalogue.shared.tracks.complete(i)?.artwork(pixels: 600)
                        }
                    }
                    if let u = address.flatMap(URL.init(string:)) { picture = try await Self.download(u) }
                    if picture == nil, library.settings.onlineArtwork {
                        picture = await Task.detached(priority: .utility) { OnlineArtwork.find(title: m.title, artist: m.artist, album: m.album) }.value
                    }
                    failures = 0
                    unknown[m.key] = picture == nil ? Date() : nil
                } catch {
                    if Task.isCancelled { return }
                    // no connection, or the catalogue wants a rest: what is left is asked for next time
                    failures += 1; problem = error.localizedDescription
                }
            }
            if let picture { ready.append((m, picture)); songs += m.trackIds.count }
            progress?.done += 1; progress?.found = songs
            if ready.count >= 12 { await keep(&ready) }
            if failures >= 3 { break }
        }
        await keep(&ready)
        try? JSONEncoder.seemless.encode(unknown).write(to: file, options: .atomic)
        let found = "\(songs) song\(songs == 1 ? "" : "s") got a picture."
        result = failures >= 3 ? "\(found) Then the catalogue could not be reached: \(problem ?? ""). The rest follows next time." : found
    }

    @MainActor private func keep(_ ready: inout [(MissingArtwork, Data)]) async {
        guard !ready.isEmpty else { return }
        let l = ready; ready = []
        let store = library.store
        try? FileManager.default.createDirectory(at: store.artworkDirectory, withIntermediateDirectories: true)
        let targets = l.map { m, d in (m.trackIds.map { ($0, store.artworkURL(for: $0)) }, d) }
        let written = await Task.detached(priority: .utility) {
            targets.flatMap { list, d in list.compactMap { id, u in (try? d.write(to: u, options: .atomic)) != nil ? id : nil } }
        }.value
        while isBusy(), !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
        // one that was given a picture by hand meanwhile keeps the mark of the hand
        for id in written where library.track(id) != nil { store.update(id) { $0.hasArtwork = true }; library.artworkChanged(id) }
        library.refresh(); library.scheduleSave()
    }

    private static func download(_ u: URL) async throws -> Data? {
        guard u.scheme == "https" else { return nil }
        let (d, r) = try await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 20))
        guard (r as? HTTPURLResponse)?.statusCode == 200, UIImage(data: d) != nil else { return nil }
        return d
    }
}

/// Account › Sync › Pictures of Songs.
struct ArtworkFinderSection: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var sync: SyncService
    @ObservedObject var finder: ArtworkFinder

    var body: some View {
        Section {
            if sync.isOn {
                Toggle("Get Pictures by Itself", isOn: Binding(get: { sync.findsPictures }, set: { sync.findsPictures = $0 })).accessibilityIdentifier("sync.pictures")
            }
            if let p = finder.progress {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) { Text("\(p.done) of \(p.total) albums, \(p.found) songs got a picture").font(.footnote) }
                Button("Stop") { finder.stop() }
            } else {
                Button("Get Missing Pictures Now") { finder.look() }.accessibilityIdentifier("sync.pictures.now")
                if let r = finder.result { Text(r).font(.footnote).foregroundStyle(Theme.secondaryText) }
            }
        } header: { Text("Pictures of Songs") } footer: {
            Text("Seemless looks up each album without a picture in Apple’s catalogue. Only artist, album and song names are sent. A picture you chose yourself is never replaced.")
        }
    }
}
