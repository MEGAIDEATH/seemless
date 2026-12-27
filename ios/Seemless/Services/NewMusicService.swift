import Foundation
import Combine
import SeemlessCore

/// New: catalogue releases and songs for the artists the user listens to and follows. Runs only with
/// Online Discovery on, sends only artist names and catalogue identifiers to Apple's iTunes catalogue,
/// caches every answer (three days for releases, three months for an artist's identifier) and never
/// touches playback.
final class NewMusicService: ObservableObject {
    enum Phase: Equatable { case idle, working(done: Int, total: Int), ready, failed(String) }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var newReleases: [NewMusic.Release] = []
    @Published private(set) var earlierReleases: [NewMusic.Release] = []
    @Published private(set) var songs: [NewMusic.SongPick] = []
    @Published private(set) var seeds: [NewMusic.Seed] = []
    @Published private(set) var updatedAt: Date?

    private let library: LibraryModel
    private let client: ITunesDiscoveryClient
    private var task: Task<Void, Never>?
    private static let idsKey = "new.artistIds"

    init(library: LibraryModel) {
        self.library = library
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/New", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 20_000_000) }
        client = ITunesDiscoveryClient(http: UITestDownloads.isActive ? UITestDownloads.http : URLSessionFetcher(), cache: UITestDownloads.isActive ? nil : cache, country: Locale.current.region?.identifier ?? "US")
    }

    var allowed: Bool { library.settings.onlineDiscovery }

    /// Once a day when New is opened; `force` for pull to refresh (cached answers are still used).
    @MainActor func refresh(force: Bool = false) {
        guard allowed else { phase = .idle; return }
        if case .working = phase { return }
        if !force, let u = updatedAt, Date().timeIntervalSince(u) < 86_400, !newReleases.isEmpty || !songs.isEmpty { return }
        let tracks = library.tracks, history = library.history.records, followed = library.store.followedArtists
        let client = self.client
        task?.cancel()
        task = Task { [weak self] in
            let seeds = await Task.detached(priority: .utility) { NewMusic.seeds(tracks: tracks, history: history, followed: followed) }.value
            let genres = await Task.detached(priority: .utility) { NewMusic.genres(tracks: tracks, history: history) }.value
            guard let self else { return }
            self.seeds = seeds
            self.phase = .working(done: 0, total: seeds.count)
            var ids: [String: Int] = (UserDefaults.standard.dictionary(forKey: Self.idsKey) as? [String: Int]) ?? [:]
            for f in followed { if let c = f.catalogueId { ids[f.key] = c } }
            var failures = 0
            for (i, s) in seeds.enumerated() {
                if Task.isCancelled { return }
                if ids[s.key] == nil {
                    do { if let id = try await client.artistId(s.name) { ids[s.key] = id } }
                    catch { failures += 1; Diagnostics.shared.log.record(.network, "New: artist lookup failed", error: error) }
                }
                self.phase = .working(done: i + 1, total: seeds.count)
            }
            UserDefaults.standard.set(ids, forKey: Self.idsKey)
            let known = seeds.compactMap { ids[$0.key] }
            var albums: [CatalogueItem] = [], found: [CatalogueItem] = []
            // releases of every seed; songs of the twelve strongest
            for batch in stride(from: 0, to: known.count, by: 10).map({ Array(known[$0..<min($0 + 10, known.count)]) }) {
                if Task.isCancelled { return }
                do { albums += try await client.albums(artistIds: batch) } catch { failures += 1; Diagnostics.shared.log.record(.network, "New: releases lookup failed", error: error) }
            }
            let strongest = Array(seeds.prefix(12).compactMap { ids[$0.key] })
            for batch in stride(from: 0, to: strongest.count, by: 10).map({ Array(strongest[$0..<min($0 + 10, strongest.count)]) }) {
                if Task.isCancelled { return }
                do { found += try await client.songs(artistIds: batch) } catch { failures += 1; Diagnostics.shared.log.record(.network, "New: songs lookup failed", error: error) }
            }
            let (r, picks) = await Task.detached(priority: .utility) {
                (NewMusic.releases(albums, seeds: seeds, library: tracks), NewMusic.songs(found, seeds: seeds, library: tracks, genres: genres))
            }.value
            if Task.isCancelled { return }
            self.newReleases = r.new; self.earlierReleases = r.earlier; self.songs = picks
            self.updatedAt = Date()
            if albums.isEmpty && found.isEmpty && failures > 0 {
                self.phase = .failed("Apple’s catalogue could not be reached. Try again later.")
            } else {
                self.phase = .ready
            }
        }
    }

    func cancel() { task?.cancel(); task = nil; if case .working = phase { phase = .idle } }
}
