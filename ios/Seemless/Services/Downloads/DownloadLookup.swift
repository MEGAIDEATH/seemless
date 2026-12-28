import Foundation
import SeemlessCore

/// What a Download button stands on: a song, an album or an artist, from the catalogue or the library.
struct DownloadRequest: Identifiable {
    enum Context { case song, album, artist }
    let id = UUID()
    var context: Context
    /// Known from the catalogue, or only its names when it comes from the library.
    var song: CatalogueItem?
    var album: CatalogueItem?
    var artist: String?
    var artistId: Int?
    /// A picture to show: the library song's artwork, else the catalogue's.
    var artworkTrackId: UUID?
    /// A song of the catalogue has only itself to offer, so its button needs no choices.
    var isSingleChoice = false
    /// Songs of a list that was imported (`SongListImportView`).
    var list: [CatalogueItem]?

    var title: String { song?.name ?? album?.name ?? artist ?? "" }
    var artworkURL: String? { (song ?? album)?.artwork(pixels: 400) }

    /// A song or release from New.
    init(_ i: CatalogueItem) {
        context = i.kind == .track ? .song : .album
        if i.kind == .track { song = i } else { album = i }
        artist = i.artist; artistId = i.artistId
        isSingleChoice = context == .song
        if i.kind == .artist { context = .artist; song = nil; album = nil; artist = i.name }
    }
    init(track t: Track) {
        var i = CatalogueItem(kind: .track, name: t.title)
        i.artist = t.artist; i.album = t.album; i.albumArtist = t.albumArtist; i.durationMs = t.durationMs
        i.trackId = t.catalogue?.trackId; i.albumId = t.catalogue?.albumId
        context = .song; song = i
        artist = t.artist ?? t.albumArtist; artistId = t.catalogue?.artistId; artworkTrackId = t.id
    }
    init(album a: AlbumSummary, tracks: [Track]) {
        var i = CatalogueItem(kind: .album, name: a.title)
        i.artist = a.artist
        i.albumId = tracks.lazy.compactMap { $0.catalogue?.albumId }.first
        context = .album; album = i
        artist = a.artist; artworkTrackId = a.artworkTrackId
    }
    init(artist name: String, catalogueId: Int?, artworkTrackId: UUID? = nil) {
        context = .artist; artist = name; artistId = catalogueId; self.artworkTrackId = artworkTrackId
    }
    /// Songs known by name only, all of them asked for at once.
    init(list: [CatalogueItem], named: String) {
        context = .song; album = CatalogueItem(kind: .album, name: named); self.list = list; isSingleChoice = true
    }
}

/// The catalogue, the download sources and the credits, shared by New and every download sheet.
struct DownloadServices {
    let catalogue: AppleMusicCatalogService
    let resolver: AudioSourceResolver
    let credits: MusicMetadataResolver

    static let shared: DownloadServices = {
        if UITestDownloads.isActive { return UITestDownloads.services }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Downloads", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 30_000_000) }
        let http = URLSessionFetcher()
        return DownloadServices(catalogue: AppleMusicCatalogService(http: http, cache: cache, country: Locale.current.region?.identifier ?? "US"),
                                resolver: AudioSourceResolver([AudiusSource(http: http, cache: cache),
                                                            InternetArchiveSource(http: http, cache: cache, version: OnlineSources.version)]),
                                credits: MusicMetadataResolver(client: OnlineSources.shared.musicBrainz))
    }()

    /// For the import of a finished file: waits a moment for the credits. A song without them is imported all the same.
    func waitForCredits(_ i: CatalogueItem) -> SongCredits? {
        final class Box: @unchecked Sendable { var value: SongCredits? }
        let box = Box(), done = DispatchSemaphore(value: 0), credits = credits
        let t = Task.detached(priority: .utility) { box.value = try? await credits.credits(for: i); done.signal() }
        guard done.wait(timeout: .now() + 12) == .success else { t.cancel(); return nil }
        return box.value
    }
}

/// Works out what a download would do: the songs in the catalogue, then the files the sources offer for
/// them. Nothing is downloaded here.
@MainActor final class DownloadLookup: ObservableObject {
    enum Choice { case song, album, chooseTracks, allSongs, allAlbums, chooseAlbums }
    enum Step {
        case choose
        case working(String, Double?)
        case releases([CatalogueItem])
        case tracks([CatalogueItem])
        case review(DownloadPlan)
        case failed(String)
        case added(Int)
    }
    @Published private(set) var step: Step = .choose
    /// The releases or songs with a check mark. Back returns to the list as it was left.
    @Published var picked: Set<String> = []
    /// Which kinds of release count beside albums.
    @Published var included: Set<ReleaseType> = [.ep, .single]
    /// The artist has more releases than Apple's catalogue lists.
    @Published private(set) var isCut = false
    private var offered: Step?
    /// When the library was compared for the plan that is shown.
    private(set) var compared = Date()

    let request: DownloadRequest
    private let services: DownloadServices
    private var task: Task<Void, Never>?

    init(_ r: DownloadRequest, services: DownloadServices = .shared) { request = r; self.services = services }

    private struct Problem: LocalizedError { let errorDescription: String? }

    func stop() { task?.cancel(); task = nil }
    func back() {
        stop()
        switch step { case .releases, .tracks: offered = nil; default: break }
        step = offered ?? .choose
    }
    func added(_ n: Int) { step = .added(n) }

    func choose(_ c: Choice, library: LibraryModel, downloads: DownloadQueueManager) {
        offered = nil; picked = []
        run {
            switch c {
            case .song:
                if let l = self.request.list { try await self.review(.selection, self.request.title, l, library, downloads); return }
                let s = try await self.song()
                try await self.review(.song, s.name, [s], library, downloads)
            case .album:
                let a = try await self.albumSongs()
                try await self.review(.album, a.name, a.songs, library, downloads)
            case .chooseTracks:
                let songs = try await self.albumSongs().songs
                self.picked = Set(songs.map(\.id))
                self.offer(.tracks(songs))
            case .allSongs:
                let list = try await self.discography().releases(self.included.union([.album]))
                if list.isEmpty { throw Problem(errorDescription: "Apple’s catalogue lists no releases of these kinds for \(self.artistName).") }
                try await self.releases(list, .artist, library, downloads)
            case .allAlbums:
                let list = try await self.discography().releases([.album])
                if list.isEmpty { throw Problem(errorDescription: "Apple’s catalogue lists no albums for \(self.artistName), only other releases.") }
                try await self.releases(list, .artist, library, downloads)
            case .chooseAlbums: self.offer(.releases(try await self.discography().releases))
            }
        }
    }

    private func offer(_ s: Step) { offered = s; step = s }

    /// Goes on with the releases or songs that were chosen.
    func choose(_ list: [CatalogueItem], library: LibraryModel, downloads: DownloadQueueManager) {
        run {
            if list.first?.kind == .track { try await self.review(.selection, list[0].album ?? self.request.title, list, library, downloads) }
            else { try await self.releases(list, .selection, library, downloads) }
        }
    }

    var artistName: String { request.artist.map { PrimaryArtist.withoutFeaturing($0) } ?? "this artist" }

    // MARK: steps

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        step = .working("Looking it up in Apple’s catalogue…", nil)
        task = Task { [weak self] in
            do { try await work() } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                self?.step = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func song() async throws -> CatalogueItem {
        guard let s = request.song else { throw Problem(errorDescription: "No song was chosen.") }
        var known: CatalogueItem? = s
        if s.trackId == nil || s.durationMs == nil || s.artworkURL == nil || s.albumId == nil { known = try await services.catalogue.tracks.complete(s) }
        guard let found = known else {
            throw Problem(errorDescription: "Apple’s catalogue does not know “\(s.name)” by \(s.artist ?? "this artist"), so a download could not be checked against it.")
        }
        // the album's list adds what the song's own entry leaves out: this edition's date and copyright
        if found.albumReleaseDate == nil, let a = found.albumId, let full = try? await services.catalogue.albums.songs(a).first(where: { $0.trackId == found.trackId }) { return full }
        try Task.checkCancellation()
        return found
    }

    private func albumSongs() async throws -> (name: String, songs: [CatalogueItem]) {
        let a = try await album()
        step = .working("Reading the album’s songs…", nil)
        let songs = try await services.catalogue.albums.songs(a.id)
        if songs.isEmpty { throw Problem(errorDescription: "Apple’s catalogue does not list the songs of this album.") }
        return (a.name, songs)
    }

    private func album() async throws -> (id: Int, name: String) {
        if let a = request.album {
            if let id = a.albumId { return (id, a.name) }
            if let f = try await services.catalogue.albums.find(title: a.name, artist: a.artist ?? ""), let id = f.albumId { return (id, f.name) }
            throw Problem(errorDescription: "Apple’s catalogue does not know the album “\(a.name)” by \(a.artist ?? "this artist").")
        }
        if let s = request.song, let id = s.albumId { return (id, s.album ?? s.name) }
        let s = try await song()
        guard let id = s.albumId else { throw Problem(errorDescription: "Apple’s catalogue does not say which album this song is on.") }
        return (id, s.album ?? s.name)
    }

    private func discography() async throws -> ArtistDiscography {
        var id = request.artistId
        if id == nil { id = try await services.catalogue.artists.identifier(artistName) }
        guard let id else { throw Problem(errorDescription: "Apple’s catalogue does not know \(artistName).") }
        step = .working("Reading the releases of \(artistName)…", nil)
        let list = try await services.catalogue.discographies.discography(id, name: artistName)
        isCut = !list.isComplete
        if list.releases.isEmpty { throw Problem(errorDescription: "Apple’s catalogue lists no releases for \(artistName).") }
        return list
    }

    private func releases(_ list: [CatalogueItem], _ scope: DownloadScope, _ library: LibraryModel, _ downloads: DownloadQueueManager) async throws {
        let text = "Reading the songs of \(list.count) release\(list.count == 1 ? "" : "s")…"
        step = .working(text, 0)
        let songs = try await services.catalogue.albums.songs(of: list) { [weak self] done in
            Task { @MainActor [weak self] in
                guard let self, case .working(text, _) = self.step else { return }
                self.step = .working(text, done)
            }
        }
        let listed = Set(songs.compactMap(\.albumId))
        try await review(scope, artistName, songs, library, downloads, unlisted: list.filter { !listed.contains($0.albumId ?? 0) })
    }

    private func review(_ scope: DownloadScope, _ title: String, _ asked: [CatalogueItem], _ library: LibraryModel, _ downloads: DownloadQueueManager,
                        unlisted: [CatalogueItem] = []) async throws {
        step = .working("Looking for authorized downloads…", nil)
        let answer = try await services.resolver.candidates(for: asked) { [weak self] done, total in
            guard total > 1 else { return }
            Task { @MainActor [weak self] in
                guard let self, case .working = self.step else { return }
                self.step = .working("Looking for authorized downloads…", Double(done) / Double(total))
            }
        }
        let songs = request.list == nil ? asked : try await complete(asked, for: answer.candidates)
        let isrcs = await codes(for: songs, answer.candidates)
        try Task.checkCancellation()
        let tracks = library.tracks, queue = downloads.queue
        compared = Date()
        var plan = await Task.detached(priority: .userInitiated) {
            DownloadPlan.make(scope: scope, title: title, songs: songs, candidates: answer.candidates, unreachable: answer.unreachable, isrcs: isrcs, owned: OwnedSongs(tracks), queue: queue)
        }.value
        try Task.checkCancellation()
        plan.unlisted = unlisted
        step = .review(plan)
    }

    /// The catalogue's entries for the songs of a list that a source may have. The others are not asked about:
    /// a long list would keep the catalogue busy for songs that cannot be downloaded anyway.
    private func complete(_ songs: [CatalogueItem], for candidates: [SourceCandidate]) async throws -> [CatalogueItem] {
        let offered = Set(candidates.map { SongTitle($0.title, artist: $0.artist).base })
        var out = songs
        for n in out.indices where offered.contains(SongTitle(out[n].name, artist: out[n].artist).base) {
            try Task.checkCancellation()
            // without an answer the song keeps what the list said, and a length is still needed to match it
            if let full = try? await services.catalogue.tracks.complete(out[n]) { out[n] = full }
        }
        return out
    }

    /// The ISRCs of songs for which a source names one, so that the codes can be compared. Asked for a few
    /// albums only: title, artist, version and length are compared in any case.
    private func codes(for songs: [CatalogueItem], _ candidates: [SourceCandidate]) async -> [String: [String]] {
        let named = Set(candidates.filter { $0.isrc?.isEmpty == false }.map { SongTitle($0.title, artist: $0.artist).base })
        guard !named.isEmpty else { return [:] }
        var albums = Set<Int>()
        for s in songs where albums.count < 5 && named.contains(SongTitle(s.name, artist: s.artist).base) { if let a = s.albumId { albums.insert(a) } }
        guard let k = try? await services.credits.credits(for: songs.filter { $0.albumId.map(albums.contains) == true }) else { return [:] }
        return k.mapValues(\.isrcs)
    }
}
