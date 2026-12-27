import Foundation
import SeemlessCore

/// HTTPS to Apify. Its own session: nothing is written to the system's web cache or cookies, and the
/// token is never carried on to another address (redirects are refused).
final class ApifyTransport: NSObject, HTTPPosting, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = ApifyTransport()
    private let session = URLSession(configuration: .ephemeral)

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, Int) {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = "POST"; r.httpBody = body
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return try await send(r)
    }

    /// Asks Apify whose token this is. Runs no Actor and costs nothing.
    func account(token: String) async throws -> (Data, Int) {
        var r = URLRequest(url: URL(string: "https://api.apify.com/v2/users/me")!, timeoutInterval: 15)
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return try await send(r)
    }

    private func send(_ r: URLRequest) async throws -> (Data, Int) {
        let log = Diagnostics.shared.log
        do {
            let (d, a) = try await session.data(for: r, delegate: self)
            let status = (a as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 300 { log.record(.network, "request refused", detail: "api.apify.com \(status)") }
            return (d, status)
        } catch {
            if (error as? URLError)?.code != .cancelled { log.record(.network, "request failed", detail: "api.apify.com \((error as NSError).code)") }
            throw error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// What the Metadata Fetcher is opened for.
enum FetchTarget: Identifiable, Hashable {
    case search
    case query(title: String, artist: String)
    case track(UUID)
    case album(AlbumID)
    case artist(ArtistID)
    var id: Self { self }
}

/// The Metadata Fetcher in the app: the user's Apify token, and searches with the settings applied.
final class MetadataFetcherService: ObservableObject {
    static let tokenKey = "apify.token"

    @Published private(set) var hasToken: Bool
    @Published private(set) var tokenStatus: String?
    @Published private(set) var checkingToken = false
    private unowned let library: LibraryModel
    private let source: CatalogueSource
    private let musicBrainz: (_ title: String, _ artist: String) async -> [MBRecording]

    init(library: LibraryModel, source: CatalogueSource? = nil, hasToken: Bool? = nil, musicBrainz: ((String, String) async -> [MBRecording])? = nil) {
        self.library = library
        self.source = source ?? OnlineSources.shared.fetcher
        self.hasToken = hasToken ?? (Keychain.get(Self.tokenKey) != nil)
        self.musicBrainz = musicBrainz ?? { t, a in (try? await OnlineSources.shared.musicBrainz.searchRecordings(title: t, artist: a)) ?? [] }
    }

    var ready: Bool { hasToken && library.settings.onlineMetadata }
    var requestsToday: Int { OnlineSources.shared.fetcherBudget.used() }
    static let requestsPerDay = FetcherLimits().runsPerDay
    private var country: String { Locale.current.region?.identifier ?? "US" }

    // MARK: token

    /// Keeps the token in this iPhone's Keychain, then asks Apify whether it knows it.
    @MainActor func setToken(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 10, !t.contains(where: { $0.isWhitespace || !$0.isASCII }) else { tokenStatus = "This does not look like an Apify token."; return }
        Keychain.set(t, for: Self.tokenKey)
        guard Keychain.get(Self.tokenKey) == t else { hasToken = false; tokenStatus = "The token could not be stored in the Keychain."; return }
        hasToken = true
        await checkToken()
    }

    @MainActor func removeToken() { Keychain.set(nil, for: Self.tokenKey); hasToken = false; tokenStatus = nil }

    @MainActor func checkToken() async {
        guard !checkingToken, let t = Keychain.get(Self.tokenKey) else { return }
        checkingToken = true; defer { checkingToken = false }
        do {
            let (_, status) = try await ApifyTransport.shared.account(token: t)
            tokenStatus = Self.describe(accountStatus: status)
        } catch { tokenStatus = "Apify could not be reached. The token is saved." }
    }

    static func describe(accountStatus: Int) -> String {
        switch accountStatus {
        case 200: return "Apify accepted the token."
        case 401: return "Apify did not accept this token."
        // a token limited to one Actor may not read the account
        case 403: return "The token has limited permissions. A search will show whether it may run the Actor."
        default: return "Apify could not check the token (HTTP \(accountStatus)). It is saved."
        }
    }

    func clearResults() { OnlineSources.shared.fetcherCache.clear(); objectWillChange.send() }

    // MARK: searching

    @MainActor func songs(title: String, artist: String?, limit: Int = 10) async throws -> [CatalogueItem] {
        try await run(.track(title: title, artist: artist, country: country, limit: limit))
    }
    @MainActor func albums(title: String, artist: String?) async throws -> [CatalogueItem] {
        try await run(.album(title: title, artist: artist, country: country))
    }
    @MainActor func artists(_ name: String) async throws -> [CatalogueItem] { try await run(.artist(name, country: country)) }

    @MainActor private func run(_ q: CatalogueQuery) async throws -> [CatalogueItem] {
        guard library.settings.onlineMetadata else { throw FetcherError.turnedOff }
        do { return try await source.search(q, maxAge: MetadataFetcherClient.month) }
        catch FetcherError.tokenRejected {
            tokenStatus = "Apify did not accept this token."
            throw FetcherError.tokenRejected
        }
    }

    /// The catalogue entry of a recognised or known song, only if it is clearly the same one.
    @MainActor func confidentSong(title: String, artist: String, durationMs: Int64? = nil) async -> CatalogueItem? {
        guard ready, let r = try? await songs(title: title, artist: artist) else { return nil }
        return CatalogueMatcher.rank(r, title: title, artist: artist, durationMs: durationMs).first(where: \.confident)?.item
    }
    /// The artist with exactly this name.
    @MainActor func confidentArtist(_ name: String) async -> CatalogueItem? {
        guard ready, let r = try? await artists(name) else { return nil }
        return r.first { PrimaryArtist.key($0.name) == PrimaryArtist.key(name) }
    }

    /// The entry the user picked next to what MusicBrainz says, so that differences can be reviewed.
    @MainActor func compare(_ item: CatalogueItem) async -> ReconciledMetadata {
        let mb = library.settings.onlineMetadata ? await musicBrainz(item.name, item.artist ?? "") : []
        return ReconciledMetadata.reconcile(shazam: nil, musicBrainz: mb, matchedByISRC: false, iTunes: [], catalogue: item)
    }

    /// What saving a catalogue album would change in a local album (searches for the album's songs).
    @MainActor func albumProposals(_ album: CatalogueItem, tracks: [Track]) async throws -> [AlbumProposal] {
        let songs = try await self.songs(title: album.name, artist: album.artist, limit: 50)
        return AlbumProposal.make(tracks: tracks, album: album, songs: songs)
    }
}

extension LibraryModel {
    /// Saves reviewed information into a song: the ticked fields (into the file where that is possible),
    /// where they came from, and the catalogue's identifiers.
    func save(_ proposals: [MetadataApplication.Proposal], catalogue: CatalogueInfo?, to id: UUID) throws -> TagEditOutcome {
        guard let t = track(id) else { throw NetworkError("The song is no longer in the library.") }
        let (snap, sources) = MetadataApplication.apply(proposals, to: t)
        let outcome = try editTags(id, to: snap)
        update(id) { tr in
            for (k, v) in sources { tr.provenance[k] = v }
            if let catalogue { tr.catalogue = catalogue }
        }
        return outcome
    }

    /// The album of the library a catalogue album is, if there is one.
    func localAlbum(_ i: CatalogueItem) -> AlbumSummary? {
        guard let title = i.kind == .album ? i.name : i.album else { return nil }
        let names = [i.albumArtist, i.artist].compactMap { $0 }
        return index.albums.values.first { a in TextKey.fold(a.title) == TextKey.fold(title) && names.contains { PrimaryArtist.sameLead($0, a.artist) } }
    }
    func localArtist(_ name: String) -> ArtistSummary? { index.artists[ArtistID(PrimaryArtist.key(name))] }
}
