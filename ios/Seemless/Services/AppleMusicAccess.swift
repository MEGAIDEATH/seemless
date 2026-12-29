import Foundation
import MusicKit
import StoreKit
import SeemlessCore

/// The official way into Apple Music, where this copy of Seemless has one.
///
/// Apple answers its Apple Music API only with a developer token. There are two ways to one here:
/// - **MusicKit** asks iOS for it. That works when the app is signed by a member of Apple's paid developer
///   programme with the MusicKit service switched on. A copy signed with a free account (SideStore) is refused.
/// - **An own token**, made by the user in their developer account and kept in this iPhone's Keychain.
///
/// Seemless takes no token from Apple's website or apps. Without either way the public catalogue is used,
/// which has releases but neither similar artists nor the user's Apple Music library.
final class AppleMusicAccess: ObservableObject {
    enum Way: String { case none, musicKit, ownToken }
    enum Status: Equatable {
        case off, checking, ready
        case refused(String)
    }
    static let tokenKey = "appleMusic.developerToken"
    private static let userTokenKey = "appleMusic.userToken", wayKey = "appleMusic.way", landKey = "appleMusic.storefront"

    @Published private(set) var way: Way
    @Published private(set) var status: Status
    /// Entries added to the user's Apple Music library since the app started.
    @Published private(set) var added: Set<String> = []
    private var storefront: String
    private let cache: ResponseCache?
    private let http: ((Way) -> HTTPFetching)

    init(cache: ResponseCache? = nil, http: @escaping (Way) -> HTTPFetching = { AppleMusicSigner(way: $0) }) {
        self.cache = cache ?? ResponseCache(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/AppleMusic", isDirectory: true))
        self.http = http
        let d = UserDefaults.standard
        let saved = UITestDownloads.isActive || UITestSeed.isActive ? Way.none : Way(rawValue: d.string(forKey: Self.wayKey) ?? "") ?? .none
        let usable = saved == .ownToken && Keychain.get(Self.tokenKey) == nil ? Way.none : saved
        way = usable
        status = usable == .none ? .off : .ready
        storefront = d.string(forKey: Self.landKey) ?? Locale.current.region?.identifier ?? "US"
        if let c = self.cache { DispatchQueue.global(qos: .utility).async { c.trim(maxBytes: 20_000_000) } }
    }

    var ready: Bool { status == .ready }
    /// The official API, when it answers this app.
    var api: AppleMusicAPI? { ready ? AppleMusicAPI(http: http(way), cache: cache, storefront: storefront) : nil }

    /// An answer that means the token is no longer good. Everything goes on with the public catalogue.
    @MainActor func noticed(_ error: Error) {
        guard ready, case OnlineError.unavailable(_, let code)? = error as? OnlineError, code == 401 || code == 403 else { return }
        status = .refused(Self.explain(way, code))
    }

    // MARK: connecting

    @MainActor func connectMusicKit() async {
        status = .checking
        guard await MusicAuthorization.request() == .authorized else {
            way = .none; remember()
            status = .refused("Seemless may not use Apple Music. You can allow it in the Settings app, under Privacy & Security › Media & Apple Music.")
            return
        }
        await check(.musicKit)
    }

    @MainActor func useOwnToken(_ text: String) async {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("bearer ") { t = String(t.dropFirst(7)) }
        guard t.split(separator: ".").count == 3, !t.contains(where: \.isWhitespace) else {
            status = .refused("This is not a developer token. It is one long line with two full stops in it."); return
        }
        status = .checking
        Keychain.set(t, for: Self.tokenKey)
        Keychain.set(nil, for: Self.userTokenKey)
        await check(.ownToken)
        if !ready { Keychain.set(nil, for: Self.tokenKey) }
    }

    @MainActor func disconnect() {
        Keychain.set(nil, for: Self.tokenKey); Keychain.set(nil, for: Self.userTokenKey)
        way = .none; status = .off; remember()
    }

    /// Asks Apple one small question. Only an answer counts as connected.
    @MainActor private func check(_ w: Way) async {
        if w == .musicKit, let c = try? await MusicDataRequest.currentCountryCode { storefront = c }
        let u = URL(string: "\(AppleMusicAPI.host)/v1/storefronts/\(storefront.lowercased())")!
        do {
            let (_, code) = try await http(w).get(u, headers: [:])
            if code == 200 { way = w; status = .ready } else { way = .none; status = .refused(Self.explain(w, code)) }
        } catch {
            way = .none
            status = .refused((error as? URLError) != nil ? "Apple Music could not be reached. Try again when you are online." : Self.explain(w, 0))
        }
        remember()
    }

    @MainActor private func remember() {
        UserDefaults.standard.set(way.rawValue, forKey: Self.wayKey)
        UserDefaults.standard.set(storefront, forKey: Self.landKey)
    }

    private static func explain(_ w: Way, _ code: Int) -> String {
        w == .musicKit
            ? "Apple does not give this copy of Seemless access to Apple Music. It needs an app signed by a paid Apple Developer account with MusicKit switched on, which SideStore’s free signing is not."
            : "Apple did not accept the token\(code > 0 ? " (answer \(code))" : ""). It may have expired: a developer token lasts at most six months."
    }

    // MARK: the user's Apple Music library

    struct Refusal: LocalizedError { let errorDescription: String? }

    /// Adds an album of the catalogue to the user's Apple Music library. That is streaming music in Apple's app;
    /// no file comes to Seemless.
    /// Nil when it worked, else why not.
    @MainActor func add(_ i: CatalogueItem) async -> String? {
        do {
            if i.kind == .track, let id = i.trackId { try await addToLibrary(songId: id) } else if let id = i.albumId { try await addToLibrary(albumId: id) }
            else { return "Apple Music does not list “\(i.name)”." }
            added.insert(i.id)
            return nil
        } catch { return "“\(i.name)” was not added to Apple Music. \(error.localizedDescription)" }
    }
    func addToLibrary(albumId: Int) async throws { try await add(albumId, album: true) }
    func addToLibrary(songId: Int) async throws { try await add(songId, album: false) }

    private func add(_ id: Int, album: Bool) async throws {
        guard ready else { throw Refusal(errorDescription: "Seemless is not connected to Apple Music.") }
        switch way {
        case .none: throw Refusal(errorDescription: "Seemless is not connected to Apple Music.")
        case .musicKit:
            let item = MusicItemID(String(id))
            let gone = Refusal(errorDescription: "Apple Music does not have this in your country.")
            if album {
                guard let a = try await MusicCatalogResourceRequest<MusicKit.Album>(matching: \.id, equalTo: item).response().items.first else { throw gone }
                try await MusicLibrary.shared.add(a)
            } else {
                guard let s = try await MusicCatalogResourceRequest<MusicKit.Song>(matching: \.id, equalTo: item).response().items.first else { throw gone }
                try await MusicLibrary.shared.add(s)
            }
        case .ownToken:
            guard let token = Keychain.get(Self.tokenKey) else { throw Refusal(errorDescription: "The Apple Music token is missing.") }
            let user = try await userToken(token)
            var r = URLRequest(url: URL(string: "\(AppleMusicAPI.host)/v1/me/library?ids%5B\(album ? "albums" : "songs")%5D=\(id)")!, timeoutInterval: 20)
            r.httpMethod = "POST"
            r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            r.setValue(user, forHTTPHeaderField: "Music-User-Token")
            let code = (try await AppleMusicSigner.session.data(for: r).1 as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { Keychain.set(nil, for: Self.userTokenKey) }
            guard (200..<300).contains(code) else { throw Refusal(errorDescription: "Apple Music did not add it (answer \(code)). It needs an Apple Music subscription with Sync Library on.") }
        }
    }

    /// iOS gives this out after the user allowed it. It stands for their Apple Music account.
    private func userToken(_ developer: String) async throws -> String {
        if let t = Keychain.get(Self.userTokenKey) { return t }
        guard await SKCloudServiceController.requestAuthorization() == .authorized else { throw Refusal(errorDescription: "Seemless may not use your Apple Music library. You can allow it in the Settings app.") }
        let t = try await SKCloudServiceController().requestUserToken(forDeveloperToken: developer)
        Keychain.set(t, for: Self.userTokenKey)
        return t
    }
}

/// Signs requests to the Apple Music API. The token goes to Apple's host only and is never written to a cache or log.
struct AppleMusicSigner: HTTPFetching {
    let way: AppleMusicAccess.Way
    static let session = URLSession(configuration: .ephemeral)

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        guard url.scheme == "https", url.host == URL(string: AppleMusicAPI.host)?.host else { throw URLError(.unsupportedURL) }
        var r = URLRequest(url: url, timeoutInterval: 20)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        switch way {
        case .none: return (Data(), 401)
        case .ownToken:
            guard let t = Keychain.get(AppleMusicAccess.tokenKey) else { return (Data(), 401) }
            r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
            let (d, a) = try await Self.session.data(for: r)
            return (d, (a as? HTTPURLResponse)?.statusCode ?? 0)
        case .musicKit:
            do {
                let a = try await MusicDataRequest(urlRequest: r).response()
                return (a.data, a.urlResponse.statusCode)
            } catch let e as MusicDataRequest.Error { return (Data(), e.status) }
            catch is MusicTokenRequestError { return (Data(), 401) }
        }
    }
}
