import Foundation
import Combine
import SeemlessCore

/// New and Following: catalogue releases and songs for the artists the user listens to and follows. Runs
/// only with Online Discovery on, sends only artist names and catalogue identifiers to Apple's iTunes
/// catalogue, caches every answer (three days for releases, three months for an artist's identifier) and
/// never touches playback.
final class NewMusicService: ObservableObject {
    enum Phase: Equatable { case idle, working(done: Int, total: Int), ready, failed(String) }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var featured: [NewMusic.Feature] = []
    @Published private(set) var latestSongs: [NewMusic.SongPick] = []
    @Published private(set) var newReleases: [NewMusic.Release] = []
    @Published private(set) var earlierReleases: [NewMusic.Release] = []
    @Published private(set) var songs: [NewMusic.SongPick] = []
    @Published private(set) var following = FollowingFeed()
    @Published private(set) var updatedAt: Date?
    /// Every release and song of the last refresh and of release monitoring, for the Artists Profiles.
    @Published private(set) var news = CatalogueNews()
    /// What of the catalogue is in the library.
    @Published private(set) var owned = OwnedCatalogue()

    private let library: LibraryModel
    private let client: ITunesDiscoveryClient
    private let files: URL
    private var task: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []
    private var featureLog: NewMusic.FeatureLog
    private var followingLog: FollowingLog
    private static let idsKey = "new.artistIds"

    /// The catalogue's answers of the last refresh, so a change of the library or the follows shows at once.
    private struct Answers { var ids: [String: Int] = [:]; var albums: [CatalogueItem] = []; var recent: [CatalogueItem] = []; var popular: [CatalogueItem] = [] }
    private var answers = Answers()
    private var finds: [FoundRelease] = []

    init(library: LibraryModel) {
        self.library = library
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/New", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 20_000_000) }
        client = ITunesDiscoveryClient(http: UITestCatalogue.isActive ? UITestCatalogue.http : URLSessionFetcher(), cache: UITestCatalogue.isActive ? nil : cache, country: Locale.current.region?.identifier ?? "US")
        files = library.store.directory
        featureLog = Self.read(files, "featured.json") ?? NewMusic.FeatureLog()
        followingLog = Self.read(files, "following-seen.json") ?? FollowingLog()
        library.$index.debounce(for: .seconds(1), scheduler: DispatchQueue.main).sink { [weak self] index in
            DispatchQueue.global(qos: .utility).async {
                let o = OwnedCatalogue(index)
                DispatchQueue.main.async { self?.owned = o }
            }
        }.store(in: &bag)
    }

    var allowed: Bool { library.settings.onlineDiscovery }

    /// Once a day when New is opened; `force` for pull to refresh and after following somebody (cached
    /// answers are still used).
    @MainActor func refresh(force: Bool = false) {
        guard allowed else { phase = .idle; return }
        if BatterySaver.isOn { if force { phase = .failed(BatterySaver.Offline().errorDescription ?? "") }; return }
        if case .working = phase, !force { return }
        if !force, let u = updatedAt, Date().timeIntervalSince(u) < 86_400, !newReleases.isEmpty || !songs.isEmpty || !following.updates.isEmpty { return }
        let tracks = library.tracks, history = library.history.records, followed = library.store.followedArtists
        let client = self.client
        task?.cancel()
        task = Task { @MainActor [weak self] in
            let seeds = await Task.detached(priority: .utility) { NewMusic.seeds(tracks: tracks, history: history, followed: followed) }.value
            guard let self, !Task.isCancelled else { return }
            self.phase = .working(done: 0, total: seeds.count)
            var a = Answers()
            a.ids = (UserDefaults.standard.dictionary(forKey: Self.idsKey) as? [String: Int]) ?? [:]
            for f in followed { if let c = f.catalogueId { a.ids[f.key] = c } }
            var failures = 0
            func attempt(_ what: String, _ work: () async throws -> Void) async {
                do { try await work() } catch {
                    if Task.isCancelled { return }
                    failures += 1; Diagnostics.shared.log.record(.network, "New: \(what) lookup failed", error: error)
                }
            }
            // followed artists first, so Following fills first
            let order = seeds.filter(\.followed) + seeds.filter { !$0.followed }
            for (i, s) in order.enumerated() {
                if a.ids[s.key] == nil { await attempt("artist") { if let id = try await client.artistId(s.name) { a.ids[s.key] = id } } }
                if Task.isCancelled { return }
                self.phase = .working(done: i + 1, total: order.count)
            }
            UserDefaults.standard.set(a.ids, forKey: Self.idsKey)
            func batches(_ s: [NewMusic.Seed]) -> [[Int]] {
                let ids = s.compactMap { a.ids[$0.key] }
                return stride(from: 0, to: ids.count, by: 10).map { Array(ids[$0..<min($0 + 10, ids.count)]) }
            }
            for b in batches(order) {
                await attempt("releases") { a.albums += try await client.albums(artistIds: b) }
                if Task.isCancelled { return }
            }
            await self.show(a, seeds: seeds, tracks: tracks, history: history)
            for b in batches(order) {
                await attempt("recent songs") { a.recent += try await client.songs(artistIds: b) }
                if Task.isCancelled { return }
            }
            for b in batches(Array(seeds.prefix(12))) {
                await attempt("songs") { a.popular += try await client.songs(artistIds: b, newest: false) }
                if Task.isCancelled { return }
            }
            await self.show(a, seeds: seeds, tracks: tracks, history: history, complete: true)
            if Task.isCancelled { return }
            self.updatedAt = Date()
            self.phase = a.albums.isEmpty && a.recent.isEmpty && failures > 0 ? .failed("Apple’s catalogue could not be reached. Try again later.") : .ready
        }
    }

    /// Works out every section from the catalogue's answers, off the main thread.
    @MainActor private func show(_ a: Answers, seeds: [NewMusic.Seed], tracks: [Track], history: [ListenRecord], complete: Bool = false) async {
        let r = await Task.detached(priority: .utility) { () -> (new: [NewMusic.Release], earlier: [NewMusic.Release], latest: [NewMusic.SongPick], picks: [NewMusic.SongPick]) in
            let rel = NewMusic.releases(a.albums, seeds: seeds, library: tracks)
            return (rel.new, rel.earlier, NewMusic.latestSongs(a.recent, seeds: seeds, library: OwnedSongs(tracks)),
                    NewMusic.songs(a.popular, seeds: seeds, library: tracks, genres: NewMusic.genres(tracks: tracks, history: history)))
        }.value
        if Task.isCancelled { return }
        answers = a
        newReleases = r.new; earlierReleases = r.earlier
        if complete {
            latestSongs = r.latest; songs = r.picks
            featured = NewMusic.featured(releases: r.new + r.earlier, songs: r.picks, seeds: seeds, log: &featureLog)
            write(featureLog, "featured.json")
        }
        rebuildFollowing()
    }

    /// Finds of release monitoring. They count whether or not New has asked the catalogue today.
    @MainActor func found(_ l: [FoundRelease]) { finds = l; rebuildFollowing() }

    @MainActor private func rebuildFollowing() {
        let there = Set(answers.albums.map(\.id))
        var ids = answers.ids
        for f in finds where ids[f.artistKey] == nil { ids[f.artistKey] = f.item.artistId }
        let feed = FollowingFeed.build(followed: library.store.followedArtists, ids: ids, albums: finds.map(\.item).filter { !there.contains($0.id) } + answers.albums, songs: answers.recent, log: followingLog)
        if feed != following { following = feed }
        let a = answers, f = finds.map(\.item)
        newsWork?.cancel()
        newsWork = Task { @MainActor [weak self] in
            let n = await Task.detached(priority: .utility) { CatalogueNews(releases: a.albums + f, songs: a.recent + a.popular) }.value
            if !Task.isCancelled, let self, n != self.news { self.news = n }
        }
    }
    private var newsWork: Task<Void, Never>?

    /// Following was changed: who is no longer followed disappears at once, somebody new is looked up.
    @MainActor func followsChanged() {
        followingLog.keep(only: library.store.followedArtists)
        rebuildFollowing()
        refresh(force: true)
    }

    /// The user leaves Following: what was shown is not new any more next time.
    @MainActor func followingVisited() {
        guard !following.updates.isEmpty else { return }
        followingLog.visited(following)
        write(followingLog, "following-seen.json")
        rebuildFollowing()
    }

    func cancel() { task?.cancel(); task = nil; if case .working = phase { phase = .idle } }

    private static func read<T: Decodable>(_ dir: URL, _ name: String) -> T? { (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? JSONDecoder.seemless.decode(T.self, from: $0) } }
    private func write<T: Encodable>(_ v: T, _ name: String) { if let d = try? JSONEncoder.seemless.encode(v) { try? d.write(to: files.appendingPathComponent(name), options: .atomic) } }
}

/// Which catalogue songs and albums the library has.
struct OwnedCatalogue {
    private var songs = OwnedSongs()
    private var albums: [String: AlbumID] = [:]
    private var counts: [AlbumID: Int] = [:]
    init() {}
    init(_ index: LibraryIndex) {
        songs = OwnedSongs(Array(index.tracks.values))
        for a in index.albums.values where !a.isUnknownAlbum { albums[Self.key(a.title, a.artist)] = a.id; counts[a.id] = a.trackCount }
    }
    private static func key(_ title: String, _ artist: String) -> String { TextKey.fold(title) + "|" + PrimaryArtist.key(PrimaryArtist.withoutFeaturing(artist)) }
    func song(_ i: CatalogueItem) -> UUID? { songs.find(i) }
    func album(_ i: CatalogueItem) -> AlbumID? { albums[Self.key(i.name, i.albumArtist ?? i.artist ?? "")] }
    /// How many songs of the release are there.
    func songCount(_ i: CatalogueItem) -> Int { album(i).flatMap { counts[$0] } ?? 0 }
}
