import Foundation
import SeemlessCore

/// What an Artists Profile shows: the discography, the most popular songs, Apple's words about the artist, their
/// picture on Apple Music and similar artists. Asked for one artist at a time, when their profile (or card) is
/// opened, and cached. Apple's catalogue needs Online Discovery; Similar artists come with either of the
/// two switches: an artist's name goes to MusicBrainz and its public identifier to ListenBrainz. Last.fm needs Online Information.
///
/// The official Apple Music API answers when Seemless is connected to it (`AppleMusicAccess`); otherwise, and
/// when it fails, the public catalogue does.
final class ArtistPageService: ObservableObject {
    struct Page: Equatable {
        var catalogueId: Int?
        var artist: AppleMusicArtist?
        var discography: [CatalogueItem] = []
        var popular: [CatalogueItem] = []
        /// The newest songs first.
        var recent: [CatalogueItem] = []
        /// When everything above was answered; nil until then.
        var loadedAt: Date?
        var loading = false
        var problem: String?
        /// All of one kind (see `SimilarArtist.Basis`): Apple's own list, else other listeners', else the same genre.
        var similar: [SimilarArtist] = []
        var similarState = Similar.unasked
        /// Where Apple's list goes on.
        var similarNext: String?
        enum Similar: Equatable { case unasked, loading, done }
    }
    /// By artist key.
    @Published private(set) var pages: [String: Page] = [:]
    /// What New, Following and release monitoring found. It belongs on the profiles as well (see `discography(of:)`).
    @Published private(set) var news = CatalogueNews()
    /// Picture addresses by artist key ("" when Apple has none).
    @Published private(set) var pictures: [String: String] = [:]

    private let library: LibraryModel
    private let catalogue: ITunesDiscoveryClient
    private let appleMusic: AppleArtistPictures
    private let similarity: ListenBrainzSimilar
    private let musicBrainzId: (String) async -> String?
    private let access: AppleMusicAccess?
    private weak var info: ArtistInfoService?
    private var asking: [String: Task<Void, Never>] = [:]

    init(library: LibraryModel, access: AppleMusicAccess? = nil, info: ArtistInfoService? = nil, http given: HTTPFetching? = nil, musicBrainzId: ((String) async -> String?)? = nil) {
        self.library = library; self.access = access; self.info = info
        self.musicBrainzId = musicBrainzId ?? (UITestCatalogue.isActive ? { _ in UITestCatalogue.listener } : { name in
            // only an exact name: another artist's neighbours would be worse than none
            let l = (try? await OnlineSources.shared.musicBrainz.searchArtists(name)) ?? []
            return l.first { $0.score >= 90 && TextKey.fold($0.name) == TextKey.fold(name) }?.id
        })
        let test = UITestCatalogue.isActive || given != nil
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Artists", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 30_000_000) }
        let http: HTTPFetching = given ?? (test ? UITestCatalogue.http : URLSessionFetcher()), country = Locale.current.region?.identifier ?? "US"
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

    /// Fills the profile of an artist: releases and songs first, similar artists after them.
    @MainActor func load(_ a: OnlineArtist) async {
        await loadCatalogue(a)
        await loadSimilar(a)
    }

    /// The user pulled the profile down: releases and songs are asked for again.
    @MainActor func reload(_ a: OnlineArtist) async { await loadCatalogue(a, maxAge: 300) }

    /// New releases must be on the profile the day they are out: it is asked for again when it is older than this.
    private static let profileAge: TimeInterval = 6 * 3_600

    @MainActor func learned(_ n: CatalogueNews) { if n != news { news = n } }

    /// The releases of a profile: Apple's list and whatever New or release monitoring found beyond it.
    @MainActor func discography(of a: OnlineArtist) -> [CatalogueItem] {
        let p = pages[a.key]
        return CatalogueNews.merge(p?.discography ?? [], news.releases(by: a.name, id: p?.catalogueId ?? a.catalogueId))
    }
    /// The newest songs of a profile, in the same way. Those of its popular songs count too.
    @MainActor func latestSongs(of a: OnlineArtist) -> [CatalogueItem] {
        let p = pages[a.key]
        return CatalogueNews.merge(CatalogueNews.merge(p?.recent ?? [], news.songs(by: a.name, id: p?.catalogueId ?? a.catalogueId)), p?.popular ?? [])
    }
    /// The popular songs of a profile, followed by songs that New suggested and the list does not have. Those of the
    /// last year are among the latest songs.
    @MainActor func popularSongs(of a: OnlineArtist) -> [CatalogueItem] {
        let p = pages[a.key]
        return CatalogueNews.merge(p?.popular ?? [], news.songs(by: a.name, id: p?.catalogueId ?? a.catalogueId).filter { !ArtistCatalogue.isLatest($0) })
    }

    @MainActor private func loadCatalogue(_ a: OnlineArtist, maxAge: TimeInterval = ArtistPageService.profileAge) async {
        let key = a.key
        guard library.settings.onlineDiscovery, pages[key]?.loading != true else { return }
        if let at = pages[key]?.loadedAt, Date().timeIntervalSince(at) < maxAge { return }
        pages[key, default: Page()].loading = true
        pages[key]?.problem = nil
        defer { pages[key]?.loading = false }
        do {
            guard let id = try await identifier(a.name, key, a.catalogueId) else {
                pages[key]?.problem = "Apple’s catalogue does not know \(a.name)."; return
            }
            pages[key]?.catalogueId = id
            if let api = access?.api, await official(api, id, key, maxAge) {
                if pictures[key] == nil { await picture(name: a.name, key: key, catalogueId: id) }
            } else {
                pages[key]?.discography = try await catalogue.discography(id, maxAge: maxAge)
                if pictures[key] == nil { await picture(name: a.name, key: key, catalogueId: id) }
                pages[key]?.recent = try await catalogue.songs(artistIds: [id], perArtist: 25, maxAge: maxAge)
                pages[key]?.popular = try await catalogue.songs(artistIds: [id], perArtist: 25, newest: false)
            }
            pages[key]?.loadedAt = Date()
            library.fillFromCatalogue(pages[key]?.popular ?? [])
        } catch {
            if !Task.isCancelled { pages[key]?.problem = error.localizedDescription }
        }
    }

    /// The same from the Apple Music API. False: it did not answer, so the public catalogue is asked.
    @MainActor private func official(_ api: AppleMusicAPI, _ id: Int, _ key: String, _ maxAge: TimeInterval) async -> Bool {
        do {
            let d = try await api.discography(artistId: id)
            guard !d.releases.isEmpty else { return false }
            // the long list may be a kept answer; the newest releases never are
            pages[key]?.discography = CatalogueNews.merge((try? await api.recentReleases(artistId: id)) ?? [], d.releases)
            pages[key]?.recent = (try? await catalogue.songs(artistIds: [id], perArtist: 25, maxAge: maxAge)) ?? []
            pages[key]?.popular = (try? await api.topSongs(artistId: id).items) ?? []
            if pages[key]?.popular.isEmpty != false { pages[key]?.popular = (try? await catalogue.songs(artistIds: [id], perArtist: 25, newest: false)) ?? [] }
            if let x = try? await api.artist(id) {
                pages[key]?.artist = x
                if let t = x.artwork { pictures[key] = t }
            }
            return true
        } catch { access?.noticed(error); return false }
    }

    // MARK: similar artists

    /// Apple's similar artists; when Apple names none (or cannot be asked), artists that other listeners play as
    /// well. When those are few, artists follow whose songs the catalogue lists under the same genre, and only then
    /// artists of that genre whom the user has. Nothing is made up when nobody knows any.
    @MainActor func loadSimilar(_ a: OnlineArtist) async {
        let key = a.key, may = library.settings
        guard may.onlineDiscovery || may.onlineMetadata, pages[key]?.similar.isEmpty != false, pages[key]?.similarState != .loading else { return }
        pages[key, default: Page()].similarState = .loading
        var found: [SimilarArtist] = [], next: String?
        if may.onlineDiscovery, let api = access?.api, let id = (try? await identifier(a.name, key, a.catalogueId)) ?? nil {
            do {
                let p = try await api.similarArtists(artistId: id)
                found = SimilarArtist.merge([p.items.map { SimilarArtist($0) }], of: a.name, limit: 100); next = p.next
                learn(p.items)
            } catch { access?.noticed(error) }
        }
        if found.isEmpty {
            var lists: [[SimilarArtist]] = []
            var id = a.musicBrainzId ?? info?.profile(key)?.musicBrainzId
            if id == nil { id = await musicBrainzId(a.name) }
            if let id, let l = try? await similarity.similar(to: id, limit: 40) { lists.append(l) }
            lists.append((info?.profile(key)?.similar ?? []).map { SimilarArtist(name: $0, source: "Last.fm") })
            found = SimilarArtist.merge(lists, of: a.name, limit: 40); next = nil
        }
        if found.count < Self.enough, may.onlineDiscovery {
            let genres = genres(of: a)
            if let g = genres.first(where: { GenreProfile(own: [$0])?.primary.broad == false }), let s = try? await catalogue.songs(genre: g) {
                found = SimilarArtist.merge([found + SimilarArtist.ofGenre(s, of: a.name, genres: genres)], of: a.name, limit: 24)
            }
        }
        if found.isEmpty { found = byGenre(a); next = nil }
        if Task.isCancelled && found.isEmpty { pages[key]?.similarState = .unasked; return }
        pages[key]?.similar = found
        pages[key]?.similarNext = next
        pages[key]?.similarState = .done
    }

    /// With fewer similar artists than this, artists of the same genre are added.
    private static let enough = 10

    /// The next part of Apple's list, when the user has scrolled to its end.
    @MainActor func moreSimilar(_ a: OnlineArtist) async {
        let key = a.key
        guard let p = pages[key], let next = p.similarNext, let id = p.catalogueId, let api = access?.api, p.similarState == .done else { return }
        pages[key]?.similarNext = nil
        do {
            let more = try await api.similarArtists(artistId: id, next: next)
            pages[key]?.similar = SimilarArtist.merge([p.similar + more.items.map { SimilarArtist($0) }], of: a.name, limit: 100)
            pages[key]?.similarNext = more.next
            learn(more.items)
        } catch { access?.noticed(error) }
    }

    /// Pictures and identifiers that came with an answer need no lookup of their own.
    @MainActor private func learn(_ l: [AppleMusicArtist]) {
        for x in l { let k = PrimaryArtist.key(x.name); if let t = x.artwork, pictures[k] == nil { pictures[k] = t } }
    }

    /// Most frequent first.
    private static func ordered(_ g: [String]) -> [String] {
        var n: [String: Int] = [:]; g.forEach { n[$0, default: 0] += 1 }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }
    /// The artist's genres: Apple's, those of their releases, of their profile, or of the user's own songs.
    @MainActor private func genres(of a: OnlineArtist) -> [String] {
        let p = pages[a.key]
        if let g = p?.artist?.genres, !g.isEmpty { return g }
        let released = Self.ordered((p?.discography ?? []).compactMap(\.genre))
        if !released.isEmpty { return released }
        if let g = info?.artistGenres[a.key], !g.isEmpty { return g }
        return library.index.artists[ArtistID(a.key)].map { Self.ordered(library.index.tracks($0.trackIds).compactMap(\.genre)) } ?? []
    }

    @MainActor private func byGenre(_ a: OnlineArtist) -> [SimilarArtist] {
        let key = a.key, known = info?.artistGenres ?? [:], ordered = Self.ordered
        let mine = genres(of: a)
        var all = library.index.artists.values.filter { $0.id.raw != key && !PrimaryArtist.isCompilation($0.name) }.sorted { $0.name < $1.name }.map { x in
            SimilarArtist.Known(name: x.name, genres: ordered(library.index.tracks(x.trackIds).compactMap(\.genre)) + (known[x.id.raw] ?? []))
        }
        for f in library.store.followedArtists where library.index.artists[ArtistID(f.key)] == nil {
            let g = pages[f.key]?.artist?.genres ?? ordered((pages[f.key]?.discography ?? []).compactMap(\.genre))
            all.append(.init(name: f.name, genres: g + (known[f.key] ?? []), catalogueId: f.catalogueId))
        }
        return SimilarArtist.byGenre(of: a.name, genres: mine, among: all)
    }

    /// For the playlist suggestions: popular songs of one artist.
    @MainActor func popularSongs(name: String, key: String, catalogueId: Int?) async -> [CatalogueItem] {
        if let l = pages[key]?.popular, !l.isEmpty { return l }
        guard library.settings.onlineDiscovery, let id = (try? await identifier(name, key, catalogueId)) ?? nil else { return [] }
        return (try? await catalogue.songs(artistIds: [id], perArtist: 25, newest: false)) ?? []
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
