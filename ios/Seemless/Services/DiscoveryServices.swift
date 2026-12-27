import Foundation
import Combine
import SeemlessCore

/// URLSession for the online metadata clients (core code is network-agnostic).
struct URLSessionFetcher: HTTPFetching {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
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
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.2" }

    private init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Metadata", isDirectory: true)
        cache = ResponseCache(directory: dir)
        let http = URLSessionFetcher()
        musicBrainz = MusicBrainzClient(http: http, cache: cache, limiter: RateLimiter(interval: 1.1), version: Self.version)
        iTunes = ITunesSearchClient(http: http, cache: cache, country: Locale.current.region?.identifier ?? "US")
        wikipedia = WikipediaClient(http: http, cache: cache, version: Self.version, language: "en")
    }
}

/// Artist information: downloaded on request (or in the background when allowed), kept on the device.
final class ArtistInfoService: ObservableObject {
    @Published private(set) var store: ArtistProfileStore
    @Published private(set) var busy: Set<String> = []
    @Published var lastError: String?
    private let file: URL
    private unowned let library: LibraryModel
    private var autoTask: Task<Void, Never>?

    init(library: LibraryModel) {
        self.library = library
        file = library.store.directory.appendingPathComponent("artist-info.json")
        store = ArtistProfileStore.load(file)
        NotificationCenter.default.addObserver(forName: .seemlessArtistInfoChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.store = ArtistProfileStore.load(self.file)
        }
    }

    func profile(_ key: String) -> ArtistProfile? { store.profiles[key] }
    var artistGenres: [String: [String]] { store.profiles.mapValues(\.genres) }

    /// Downloads (or refreshes) one artist. Needs "Online information" on.
    @MainActor func download(name: String, key: String) async {
        guard library.settings.onlineMetadata else { lastError = "Turn on Online Information in Settings › Discovery to download artist information."; return }
        guard !busy.contains(key) else { return }
        busy.insert(key); defer { busy.remove(key) }
        let s = OnlineSources.shared
        let fetcher = ArtistInfoFetcher(musicBrainz: s.musicBrainz, wikipedia: s.wikipedia)
        do {
            var p = try await fetcher.fetch(name: name, key: key, knownMusicBrainzId: store.profiles[key]?.musicBrainzId)
            p.similar = store.profiles[key]?.similar ?? []
            store.profiles[key] = p
            store.notFound[key] = nil
            save()
        } catch OnlineError.notFound {
            store.notFound[key] = Date(); save()
            lastError = "No artist information was found for \(name)."
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clear(_ key: String) { store.profiles[key] = nil; store.notFound[key] = nil; save() }
    func clearAll() { store = ArtistProfileStore(); save(); OnlineSources.shared.cache.clear() }
    /// After restoring a backup: profiles from the backup are added where none is cached here.
    func merge(_ other: ArtistProfileStore) {
        for (k, v) in other.profiles where store.profiles[k] == nil { store.profiles[k] = v }
        save()
    }

    private func save() { try? store.save(file) }

    /// Background enrichment: a few artists per session, one at a time, never re-asking for artists
    /// that were not found in the last 30 days.
    func startAutomaticDownloads() {
        guard library.settings.onlineMetadata, library.settings.artistInfoAutoDownload, autoTask == nil else { return }
        let artists = library.index.artists.values.sorted { $0.playCount > $1.playCount }
        autoTask = Task { @MainActor [weak self] in
            var done = 0
            for a in artists where done < 25 {
                guard let self, !Task.isCancelled, self.library.settings.artistInfoAutoDownload, self.library.settings.onlineMetadata,
                      ResourceGovernor.shared.policy.allowsDeferrable else { break }
                let key = a.id.raw
                if key == "unknown-artist" || self.store.profiles[key] != nil { continue }
                if let nf = self.store.notFound[key], Date().timeIntervalSince(nf) < 30 * 86_400 { continue }
                await self.download(name: a.name, key: key)
                done += 1
            }
            self?.autoTask = nil
        }
    }
    func stopAutomaticDownloads() { autoTask?.cancel(); autoTask = nil }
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
    /// Automatic updates wait while the device is hot; what the user asks for (`refresh`) does not.
    func refreshWhenCool() {
        if ResourceGovernor.shared.policy.allowsDeferrable { waitingForCool = nil; refresh(); return }
        guard waitingForCool == nil else { return }
        waitingForCool = ResourceGovernor.shared.$thermal.filter { ResourcePolicy(thermal: $0).allowsDeferrable }.first()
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
