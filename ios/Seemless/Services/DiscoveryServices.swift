import Foundation
import Combine
import SeemlessCore

/// URLSession for the online metadata clients (core code is network-agnostic).
struct URLSessionFetcher: HTTPFetching {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        if BatterySaver.isOn { throw BatterySaver.Offline() }
        var req = URLRequest(url: url, timeoutInterval: 15)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let log = Diagnostics.shared.log
        do {
            let (d, r) = try await URLSession.shared.data(for: req)
            let status = (r as? HTTPURLResponse)?.statusCode ?? 0
            // only the server's name: the address would contain what was searched for
            if status >= 400 { log.record(.network, "request refused", detail: "\(url.host ?? "") \(status)") }
            return (d, status)
        } catch {
            if (error as? URLError)?.code != .cancelled { log.record(.network, "request failed", detail: "\(url.host ?? "") \((error as NSError).code)") }
            throw error
        }
    }
}

/// One set of clients for the whole app, so the MusicBrainz limit (one request per second) is shared.
final class OnlineSources: @unchecked Sendable {
    static let shared = OnlineSources()
    let cache: ResponseCache
    let musicBrainz: MusicBrainzClient
    let iTunes: ITunesSearchClient
    let wikipedia: WikipediaClient
    /// The Apify Actor, run with the user's own token (read from the Keychain for each search).
    let fetcher: MetadataFetcherClient
    let fetcherBudget: RunBudget
    /// Apart from the other cache: these results count against the user's Apify usage.
    let fetcherCache: ResponseCache
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.2" }

    private init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Metadata", isDirectory: true)
        cache = ResponseCache(directory: dir)
        let http = URLSessionFetcher()
        musicBrainz = MusicBrainzClient(http: http, cache: cache, limiter: RateLimiter(interval: 1.1), version: Self.version)
        iTunes = ITunesSearchClient(http: http, cache: cache, country: Locale.current.region?.identifier ?? "US")
        wikipedia = WikipediaClient(http: http, cache: cache, version: Self.version, language: "en")
        let results = ResponseCache(directory: dir.deletingLastPathComponent().appendingPathComponent("Catalogue", isDirectory: true))
        let budget = RunBudget(file: LibraryModel.defaultDirectory().appendingPathComponent("fetcher-usage.json"))
        fetcherCache = results; fetcherBudget = budget
        fetcher = MetadataFetcherClient(http: ApifyTransport.shared, cache: results, budget: budget, token: { Keychain.get(MetadataFetcherService.tokenKey) })
        let metadata = cache
        DispatchQueue.global(qos: .utility).async { metadata.trim(maxBytes: 60_000_000); results.trim(maxBytes: 30_000_000) }
    }
}

/// The For You feed, computed off the main thread when the library or listening changes.
final class MixService: ObservableObject {
    @Published private(set) var feed = DiscoveryFeed()
    @Published private(set) var computing = false
    private unowned let library: LibraryModel
    private weak var artistInfo: ArtistInfoService?
    private var generation = 0

    init(library: LibraryModel, artistInfo: ArtistInfoService) { self.library = library; self.artistInfo = artistInfo }

    var preferences: ForYouPreferences { library.store.mixPreferences }

    private var waitingForCool: AnyCancellable?
    /// Automatic updates wait while the device is hot or saves battery; what the user asks for (`refresh`) does not.
    func refreshWhenCool() {
        if ResourceGovernor.shared.policy.allowsDeferrable { waitingForCool = nil; refresh(); return }
        guard waitingForCool == nil else { return }
        waitingForCool = ResourceGovernor.shared.$thermal.combineLatest(ResourceGovernor.shared.$batterySaver).filter { ResourcePolicy(thermal: $0, batterySaver: $1).allowsDeferrable }.first()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.waitingForCool = nil; self?.refresh() }
    }

    func refresh() {
        generation += 1
        let gen = generation
        let input = MixEngine.Input(tracks: library.tracks, history: library.history.records, loops: library.loops, playlists: library.playlists,
                                    artistGenres: artistInfo?.artistGenres ?? [:], preferences: preferences)
        computing = true
        Task.detached(priority: .utility) {
            let f = MixEngine.feed(input)
            await MainActor.run {
                guard gen == self.generation else { return }
                self.feed = f; self.computing = false
                var p = self.library.store.mixPreferences
                MixEngine.remember(f, in: &p)
                if p != self.library.store.mixPreferences { self.library.store.mixPreferences = p; self.library.scheduleSave() }
            }
        }
    }

    private func change(_ f: (inout ForYouPreferences) -> Void) {
        var p = library.store.mixPreferences; f(&p); library.store.mixPreferences = p; library.scheduleSave(); refresh()
    }
    func rename(_ id: String, _ title: String?) { change { $0.states[id, default: .init()].customTitle = title?.isEmpty == true ? nil : title } }
    func remove(_ id: String) { change { $0.states[id, default: .init()].removed = true } }
    func restoreRemoved() { change { for k in $0.states.keys { $0.states[k]?.removed = false } } }
    func reshuffle(_ id: String) { change { $0.states[id, default: .init()].refreshCount += 1 } }
    func exclude(track id: UUID) { change { $0.excludedTrackIds.insert(id) } }
    func exclude(artistKey: String) { change { $0.excludedArtistKeys.insert(artistKey) } }
    func clearExclusions() { change { $0.excludedTrackIds = []; $0.excludedArtistKeys = [] } }
    func setEnabled(_ on: Bool) { change { $0.enabled = on } }
    /// Saves a mix as an ordinary playlist (it stops changing).
    @discardableResult func save(_ m: Mix) -> Playlist { library.createPlaylist(m.title, trackIds: m.trackIds) }
}
