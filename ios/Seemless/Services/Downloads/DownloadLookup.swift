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

    var title: String { song?.name ?? album?.name ?? artist ?? "" }
    var artworkURL: String? { (song ?? album)?.artwork(pixels: 400) }

    /// A song or release from New.
    init(_ i: CatalogueItem) {
        context = i.kind == .track ? .song : .album
        if i.kind == .track { song = i } else { album = i }
        artist = i.artist; artistId = i.artistId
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
}

/// The catalogue and the download sources, shared by every download sheet.
struct DownloadServices {
    let catalogue: ITunesDiscoveryClient
    let resolver: DownloadResolver

    static let shared: DownloadServices = {
        if UITestDownloads.isActive { return UITestDownloads.services }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Downloads", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 30_000_000) }
        let http = URLSessionFetcher()
        return DownloadServices(catalogue: ITunesDiscoveryClient(http: http, cache: cache, country: Locale.current.region?.identifier ?? "US"),
                                resolver: DownloadResolver([AudiusSource(http: http, cache: cache),
                                                            InternetArchiveSource(http: http, cache: cache, version: OnlineSources.version)]))
    }()
}

/// Works out what a download would do: the songs in the catalogue, then the files the sources offer for
/// them. Nothing is downloaded here.
@MainActor final class DownloadLookup: ObservableObject {
    enum Choice { case song, album, allSongs, allAlbums, chooseAlbums, chooseReleases }
    enum Step {
        case choose
        case working(String, Double?)
        case releases([CatalogueItem], albumsOnly: Bool)
        case review(DownloadPlan)
        case failed(String)
        case added(Int)
    }
    @Published private(set) var step: Step = .choose
    /// The releases with a check mark. Back returns to the list as it was left.
    @Published var picked: Set<String> = []
    private var offered: (list: [CatalogueItem], albumsOnly: Bool)?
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
        if case .releases = step { offered = nil }
        step = offered.map { .releases($0.list, albumsOnly: $0.albumsOnly) } ?? .choose
    }
    func added(_ n: Int) { step = .added(n) }

    func choose(_ c: Choice, library: LibraryModel, downloads: DownloadManager) {
        offered = nil; picked = []
        run {
            switch c {
            case .song:
                let s = try await self.song()
                try await self.review(.song, s.name, [s], library, downloads)
            case .album:
                let a = try await self.album()
                self.step = .working("Reading the album’s songs…", nil)
                let songs = try await self.services.catalogue.albumSongs([a.id])
                if songs.isEmpty { throw Problem(errorDescription: "Apple’s catalogue does not list the songs of this album.") }
                try await self.review(.album, a.name, songs, library, downloads)
            case .allSongs: try await self.releases(try await self.discography(), .artist, library, downloads)
            case .allAlbums:
                let list = try await self.discography().filter { $0.releaseFormat == "Album" }
                if list.isEmpty { throw Problem(errorDescription: "Apple’s catalogue lists no albums for \(self.artistName), only EPs or singles.") }
                try await self.releases(list, .artist, library, downloads)
            case .chooseAlbums:
                let list = try await self.discography().filter { $0.releaseFormat == "Album" }
                if list.isEmpty { throw Problem(errorDescription: "Apple’s catalogue lists no albums for \(self.artistName), only EPs or singles.") }
                self.offer(list, albumsOnly: true)
            case .chooseReleases: self.offer(try await self.discography(), albumsOnly: false)
            }
        }
    }

    private func offer(_ list: [CatalogueItem], albumsOnly: Bool) {
        offered = (list, albumsOnly)
        step = .releases(list, albumsOnly: albumsOnly)
    }

    func choose(_ list: [CatalogueItem], library: LibraryModel, downloads: DownloadManager) {
        run { try await self.releases(list, .selection, library, downloads) }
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
        if s.trackId != nil, s.durationMs != nil, s.artworkURL != nil { return s }
        guard let found = try await services.catalogue.findSong(title: s.name, artist: s.artist ?? "", durationMs: s.durationMs) else {
            throw Problem(errorDescription: "Apple’s catalogue does not know “\(s.name)” by \(s.artist ?? "this artist"), so a download could not be checked against it.")
        }
        return found
    }

    private func album() async throws -> (id: Int, name: String) {
        if let a = request.album {
            if let id = a.albumId { return (id, a.name) }
            if let f = try await services.catalogue.findAlbum(title: a.name, artist: a.artist ?? ""), let id = f.albumId { return (id, f.name) }
            throw Problem(errorDescription: "Apple’s catalogue does not know the album “\(a.name)” by \(a.artist ?? "this artist").")
        }
        if let s = request.song, let id = s.albumId { return (id, s.album ?? s.name) }
        let s = try await song()
        guard let id = s.albumId else { throw Problem(errorDescription: "Apple’s catalogue does not say which album this song is on.") }
        return (id, s.album ?? s.name)
    }

    private func discography() async throws -> [CatalogueItem] {
        var id = request.artistId
        if id == nil { id = try await services.catalogue.artistId(artistName) }
        guard let id else { throw Problem(errorDescription: "Apple’s catalogue does not know \(artistName).") }
        step = .working("Reading the releases of \(artistName)…", nil)
        let list = try await services.catalogue.discography(id)
        if list.isEmpty { throw Problem(errorDescription: "Apple’s catalogue lists no releases for \(artistName).") }
        return list
    }

    private func releases(_ list: [CatalogueItem], _ scope: DownloadScope, _ library: LibraryModel, _ downloads: DownloadManager) async throws {
        let batches = ITunesDiscoveryClient.batches(list)
        var songs: [CatalogueItem] = []
        for (n, b) in batches.enumerated() {
            step = .working("Reading the songs of \(list.count) release\(list.count == 1 ? "" : "s")…", Double(n) / Double(batches.count))
            songs += try await services.catalogue.albumSongs(b)
        }
        let listed = Set(songs.compactMap(\.albumId))
        try await review(scope, artistName, songs, library, downloads, unlisted: list.filter { !listed.contains($0.albumId ?? 0) })
    }

    private func review(_ scope: DownloadScope, _ title: String, _ songs: [CatalogueItem], _ library: LibraryModel, _ downloads: DownloadManager,
                        unlisted: [CatalogueItem] = []) async throws {
        step = .working("Looking for authorized downloads…", nil)
        let answer = try await services.resolver.candidates(for: songs) { [weak self] done, total in
            guard total > 1 else { return }
            Task { @MainActor [weak self] in
                guard let self, case .working = self.step else { return }
                self.step = .working("Looking for authorized downloads…", Double(done) / Double(total))
            }
        }
        let tracks = library.tracks, queue = downloads.queue
        compared = Date()
        var plan = await Task.detached(priority: .userInitiated) {
            DownloadPlan.make(scope: scope, title: title, songs: songs, candidates: answer.candidates, unreachable: answer.unreachable, owned: OwnedSongs(tracks), queue: queue)
        }.value
        try Task.checkCancellation()
        plan.unlisted = unlisted
        step = .review(plan)
    }
}
