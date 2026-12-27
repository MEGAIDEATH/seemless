import Foundation
import SeemlessCore

/// What artist pages show from online sources: the discography, the most popular songs, the artist's
/// picture on Apple Music and similar artists. Asked for one artist at a time, when their page (or card)
/// is opened, and cached. Apple's catalogue needs Online Discovery, similar artists Online Information.
final class ArtistPageService: ObservableObject {
    struct Page: Equatable {
        var catalogueId: Int?
        var discography: [CatalogueItem] = []
        var popular: [CatalogueItem] = []
        var similar: [SimilarArtist] = []
        var loading = false
        var problem: String?
    }
    /// By artist key.
    @Published private(set) var pages: [String: Page] = [:]
    /// Picture addresses by artist key ("" when Apple has none).
    @Published private(set) var pictures: [String: String] = [:]

    private let library: LibraryModel
    private let catalogue: ITunesDiscoveryClient
    private let appleMusic: AppleArtistPictures
    private let similarity: ListenBrainzSimilar
    private var asking: [String: Task<Void, Never>] = [:]

    init(library: LibraryModel) {
        self.library = library
        let test = UITestDownloads.isActive
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Artists", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 30_000_000) }
        let http: HTTPFetching = test ? UITestDownloads.http : URLSessionFetcher(), country = Locale.current.region?.identifier ?? "US"
        catalogue = ITunesDiscoveryClient(http: http, cache: test ? nil : cache, country: country)
        appleMusic = AppleArtistPictures(http: http, cache: test ? nil : cache, country: country)
        similarity = ListenBrainzSimilar(http: http, cache: test ? nil : cache, version: OnlineSources.version)
    }

    func pictureURL(_ key: String, pixels: Int) -> URL? {
        guard let t = pictures[key], !t.isEmpty else { return nil }
        return AppleArtistPictures.url(t, width: pixels, height: pixels)
    }

    /// The identifier in Apple's catalogue: what is known already, else a lookup by name.
    @MainActor private func identifier(_ name: String, _ key: String, _ known: Int?) async throws -> Int? {
        if let id = known ?? pages[key]?.catalogueId { return id }
        return try await catalogue.artistId(name)
    }

    @MainActor func load(name: String, key: String, catalogueId: Int?, musicBrainzId: String?, lastFm: [String]) async {
        if library.settings.onlineDiscovery, pages[key]?.discography.isEmpty != false, pages[key]?.loading != true {
            pages[key, default: Page()].loading = true
            pages[key]?.problem = nil
            do {
                if let id = try await identifier(name, key, catalogueId) {
                    pages[key]?.catalogueId = id
                    pages[key]?.discography = try await catalogue.discography(id)
                    if pictures[key] == nil { await picture(name: name, key: key, catalogueId: id) }
                    pages[key]?.popular = try await catalogue.songs(artistIds: [id], perArtist: 25, newest: false)
                    library.fillFromCatalogue(pages[key]?.popular ?? [])
                } else { pages[key]?.problem = "Apple’s catalogue does not know \(name)." }
            } catch {
                if !Task.isCancelled { pages[key]?.problem = error.localizedDescription }
            }
            pages[key]?.loading = false
        }
        if library.settings.onlineMetadata {
            var lists: [[SimilarArtist]] = []
            if let id = musicBrainzId, let l = try? await similarity.similar(to: id) { lists.append(l) }
            lists.append(lastFm.map { SimilarArtist(name: $0, source: "Last.fm") })
            let all = SimilarArtist.merge(lists, of: name)
            if !all.isEmpty { pages[key, default: Page()].similar = all }
        }
    }

    /// The artist's picture for a card: one lookup at a time for each artist, asked once.
    @MainActor func picture(name: String, key: String, catalogueId: Int?) async {
        guard library.settings.onlineDiscovery, pictures[key] == nil else { return }
        if let t = asking[key] { await t.value; return }
        let t = Task { @MainActor in
            guard let id = try? await identifier(name, key, catalogueId) else { return }
            if pages[key]?.catalogueId == nil { pages[key, default: Page()].catalogueId = id }
            // "" = Apple has none; without a connection it is asked again next time
            do { pictures[key] = try await appleMusic.picture(artistId: id) ?? "" } catch {}
        }
        asking[key] = t
        await t.value
        asking[key] = nil
    }

    @MainActor func songs(ofAlbum id: Int) async throws -> [CatalogueItem] {
        let s = try await catalogue.albumSongs([id])
        library.fillFromCatalogue(s)
        return s
    }
}
