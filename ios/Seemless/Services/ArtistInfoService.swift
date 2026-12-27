import Foundation
import Combine
import SeemlessCore

/// Artist information: downloaded on request, or by itself for the cases the user allowed, and kept on
/// the device. It never touches playback: everything here is network work, one artist at a time.
///
/// Automatic downloads ("Download Artist Information Automatically") cover an artist whose page is
/// opened and, if also wanted, artists who newly appear in the library. The artists already in the
/// library are only downloaded when the user starts `downloadAll`.
/// Songs, tags and the artist an album is listed under are never changed here.
final class ArtistInfoService: ObservableObject {
    struct BulkDownload: Equatable {
        enum State: Equatable { case running, waitingForCool, finished, cancelled, stopped(String) }
        var total: Int
        var done = 0
        var downloaded = 0
        var notFound = 0
        var failed = 0
        var state: State = .running
        var active: Bool { state == .running || state == .waitingForCool }
    }
    enum Outcome: Equatable { case downloaded, notFound, failed(String), skipped }

    @Published private(set) var store: ArtistProfileStore
    @Published private(set) var busy: Set<String> = []
    /// Why the last download of an artist did not work (by artist key).
    @Published private(set) var problems: [String: String] = [:]
    @Published private(set) var bulk: BulkDownload?

    private let file: URL
    private unowned let library: LibraryModel
    private let fetch: (_ name: String, _ key: String, _ musicBrainzId: String?) async throws -> ArtistProfile
    /// The artist in the catalogue. Asked only when the user downloads one artist: every question counts
    /// against their Apify usage.
    private let catalogue: (String) async -> CatalogueItem?
    private let coolEnough: () -> Bool
    private var newArtistsTask: Task<Void, Never>?
    private var bulkTask: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []

    init(library: LibraryModel,
         fetch: ((String, String, String?) async throws -> ArtistProfile)? = nil,
         catalogue: @escaping (String) async -> CatalogueItem? = { _ in nil },
         coolEnough: @escaping () -> Bool = { ResourceGovernor.shared.policy.allowsDeferrable }) {
        self.library = library
        self.fetch = fetch ?? { name, key, id in
            let s = OnlineSources.shared
            return try await ArtistInfoFetcher(musicBrainz: s.musicBrainz, wikipedia: s.wikipedia).fetch(name: name, key: key, knownMusicBrainzId: id)
        }
        self.catalogue = catalogue
        self.coolEnough = coolEnough
        file = library.store.directory.appendingPathComponent("artist-info.json")
        store = ArtistProfileStore.load(file)
        NotificationCenter.default.addObserver(forName: .seemlessArtistInfoChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.store = ArtistProfileStore.load(self.file)
        }
    }

    func profile(_ key: String) -> ArtistProfile? { store.profiles[key] }
    var artistGenres: [String: [String]] { store.profiles.mapValues(\.genres) }
    var libraryAllowsOnline: Bool { library.settings.onlineMetadata }
    private var automatic: Bool { library.settings.onlineMetadata && library.settings.artistInfoAutoDownload }

    // MARK: one artist

    /// Downloads (or refreshes) one artist because the user asked. Needs "Online Information" on.
    @MainActor func download(name: String, key: String) async {
        guard library.settings.onlineMetadata else { problems[key] = "Turn on Online Information in Settings to download artist information."; return }
        guard await load(name: name, key: key) == .downloaded else { return }
        if let c = await catalogue(name) { attach(c, to: key) }
    }

    /// Opening an artist's page: fetches what is missing, if automatic downloads are on.
    @MainActor func pageOpened(name: String, key: String) async {
        guard automatic, store.isMissing(key) else { return }
        _ = await load(name: name, key: key)
    }

    /// Adds the catalogue's identifier, page and genre to a profile.
    @MainActor func attach(_ c: CatalogueItem, to key: String) {
        guard c.artistId != nil, var p = store.profiles[key] else { return }
        p.catalogueId = c.artistId; p.catalogueURL = c.artistURL; p.catalogueGenre = c.genre
        if !p.sources.contains(MetadataFetcherClient.sourceName) { p.sources.append(MetadataFetcherClient.sourceName) }
        store.profiles[key] = p; save()
    }

    @MainActor private func load(name: String, key: String) async -> Outcome {
        guard !busy.contains(key) else { return .skipped }
        busy.insert(key); problems[key] = nil
        defer { busy.remove(key) }
        let old = store.profiles[key]
        do {
            var p = try await fetch(name, key, old?.musicBrainzId)
            // what other services added stays
            p.similar = old?.similar ?? []
            p.catalogueId = old?.catalogueId; p.catalogueURL = old?.catalogueURL; p.catalogueGenre = old?.catalogueGenre
            if p.catalogueId != nil { p.sources.append(MetadataFetcherClient.sourceName) }
            store.profiles[key] = p; store.notFound[key] = nil; store.markSeen(key)
            save()
            return .downloaded
        } catch OnlineError.notFound {
            // a profile downloaded earlier is kept
            store.notFound[key] = Date(); store.markSeen(key); save()
            problems[key] = "No information was found for \(name)."
            return .notFound
        } catch {
            if Task.isCancelled { return .skipped }
            problems[key] = error.localizedDescription
            return .failed(error.localizedDescription)
        }
    }

    // MARK: new artists

    /// Follows the library: called once the app has started.
    func startAutomaticDownloads() {
        let settings = library.$settings.map { [$0.onlineMetadata, $0.artistInfoAutoDownload, $0.artistInfoForNewArtists] }.removeDuplicates().map { _ in () }
        library.contentChanged.merge(with: settings).debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.checkForNewArtists() } }.store(in: &bag)
    }

    @MainActor func checkForNewArtists() {
        let keys = Set(library.index.artists.keys.map(\.raw))
        let before = store.known
        let new = store.newArtists(in: keys, wanted: automatic && library.settings.artistInfoForNewArtists)
        if store.known != before { save() }
        guard !new.isEmpty, newArtistsTask == nil else { return }
        newArtistsTask = Task { @MainActor [weak self] in
            for key in new {
                guard let self, !Task.isCancelled, self.automatic, self.library.settings.artistInfoForNewArtists, self.coolEnough() else { break }
                guard self.store.isMissing(key), let a = self.library.index.artists[ArtistID(key)] else { continue }
                // no connection: they stay "new" and are tried again with the next change or start
                if case .failed = await self.load(name: a.name, key: key) { break }
            }
            self?.newArtistsTask = nil
        }
    }

    // MARK: every artist of the library

    /// The library's artists nothing is known about yet (those not found in the last 30 days are left out).
    var missingArtists: [ArtistSummary] {
        let all = library.index.artists.values.filter { store.isMissing($0.id.raw) }
        return all.sorted { a, b in a.playCount != b.playCount ? a.playCount > b.playCount : a.name < b.name }
    }
    var libraryArtistCount: Int { library.index.artists.keys.filter { $0.raw != "unknown-artist" }.count }

    /// Started by the user. Artists with cached information are not asked about again.
    @MainActor func downloadAll() {
        guard library.settings.onlineMetadata, bulk?.active != true else { return }
        let list = missingArtists
        bulk = BulkDownload(total: list.count)
        bulkTask = Task { @MainActor [weak self] in
            var failuresInARow = 0
            for a in list {
                guard let self, await self.waitUntilCool(), self.library.settings.onlineMetadata else { break }
                let key = a.id.raw
                let r: Outcome = self.store.isMissing(key) ? await self.load(name: a.name, key: key) : .skipped
                if Task.isCancelled { break }
                self.bulk?.done += 1
                switch r {
                case .downloaded: self.bulk?.downloaded += 1; failuresInARow = 0
                case .notFound: self.bulk?.notFound += 1; failuresInARow = 0
                case .skipped: break
                case .failed(let why):
                    self.bulk?.failed += 1; failuresInARow += 1
                    if failuresInARow == 3 { self.bulk?.state = .stopped(why); return }
                }
            }
            guard let self, self.bulk?.active == true else { return }
            self.bulk?.state = self.bulk?.done == self.bulk?.total ? .finished : .cancelled
        }
    }

    @MainActor func cancelDownloadAll() {
        bulkTask?.cancel(); bulkTask = nil
        if bulk?.active == true { bulk?.state = .cancelled }
    }

    /// Waits while the iPhone is hot. False when the download was cancelled meanwhile.
    @MainActor private func waitUntilCool() async -> Bool {
        while !Task.isCancelled {
            if coolEnough() { if bulk?.state == .waitingForCool { bulk?.state = .running }; return true }
            bulk?.state = .waitingForCool
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
        return false
    }

    // MARK: stored information

    func clear(_ key: String) { store.profiles[key] = nil; store.notFound[key] = nil; save() }
    func clearAll() {
        // the library's artists stay "seen": clearing must not start downloading them all again
        let seen = store.known
        store = ArtistProfileStore(); store.known = seen; save(); OnlineSources.shared.cache.clear()
    }
    /// After restoring a backup: profiles from the backup are added where none is cached here.
    func merge(_ other: ArtistProfileStore) {
        for (k, v) in other.profiles where store.profiles[k] == nil { store.profiles[k] = v }
        save()
    }

    private func save() { try? store.save(file) }
}
