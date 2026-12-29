import Foundation
import SeemlessCore

/// Connects Last.fm (the user's own API key and secret, web approval) and ListenBrainz (user token),
/// keeps credentials in the Keychain and sends queued listens in the background with back-off.
/// Nothing is sent unless the user connected the account and turned the service on.
final class ScrobbleController: ObservableObject {
    @Published private(set) var lastFmUser: String? = Keychain.get(K.lastfmUser)
    @Published private(set) var listenBrainzUser: String? = Keychain.get(K.lbUser)
    @Published private(set) var status: String?
    @Published private(set) var pendingLastFmToken: String?
    private let library: LibraryModel
    private let http: HttpTransport
    private let queue = DispatchQueue(label: "Seemless scrobbling", qos: .utility)
    private var timer: Timer?
    private var flushing = false

    enum K {
        static let apiKey = "lastfm_api_key", apiSecret = "lastfm_api_secret", lastfmSession = "lastfm_session", lastfmUser = "lastfm_user", lbToken = "listenbrainz_token", lbUser = "listenbrainz_user"
    }

    init(library: LibraryModel, http: HttpTransport = URLSessionTransport()) {
        self.library = library
        self.http = http
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in if !BatterySaver.isOn { self?.flush() } }
    }

    var hasLastFmApp: Bool { Keychain.get(K.apiKey) != nil && Keychain.get(K.apiSecret) != nil }
    func setLastFmApp(key: String, secret: String) {
        Keychain.set(key.trimmingCharacters(in: .whitespaces), for: K.apiKey); Keychain.set(secret.trimmingCharacters(in: .whitespaces), for: K.apiSecret)
        objectWillChange.send()
    }

    private func lastFm() -> LastFmClient? {
        guard let k = Keychain.get(K.apiKey), let s = Keychain.get(K.apiSecret) else { return nil }
        return LastFmClient(apiKey: k, apiSecret: s, http: http)
    }

    /// Step 1: gets a token and returns the page where the user approves Seemless.
    func beginLastFmAuth(done: @escaping (URL?) -> Void) {
        guard let c = lastFm() else { status = "Enter your Last.fm API key and secret first."; done(nil); return }
        queue.async {
            let r = Result { try c.getToken() }
            DispatchQueue.main.async {
                switch r {
                case .success(let t): self.pendingLastFmToken = t; done(URL(string: c.authURL(token: t)))
                case .failure(let e): self.status = "Last.fm: \(e.localizedDescription)"; done(nil)
                }
            }
        }
    }

    /// Step 2, after approving in the browser.
    func finishLastFmAuth() {
        guard let c = lastFm(), let t = pendingLastFmToken else { return }
        queue.async {
            let r = Result { try c.getSession(token: t) }
            DispatchQueue.main.async {
                switch r {
                case .success(let s):
                    Keychain.set(s.key, for: K.lastfmSession); Keychain.set(s.userName, for: K.lastfmUser)
                    self.lastFmUser = s.userName; self.pendingLastFmToken = nil
                    self.library.settings.lastFmEnabled = true
                    self.status = "Connected to Last.fm as \(s.userName)."
                case .failure(let e): self.status = "Last.fm has not confirmed yet: \(e.localizedDescription)"
                }
            }
        }
    }

    func disconnectLastFm() {
        Keychain.set(nil, for: K.lastfmSession); Keychain.set(nil, for: K.lastfmUser)
        lastFmUser = nil; library.settings.lastFmEnabled = false
    }

    func connectListenBrainz(token: String) {
        let c = ListenBrainzClient(http: http)
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.async {
            let r = Result { try c.validateToken(tok) }
            DispatchQueue.main.async {
                switch r {
                case .success(let user?):
                    Keychain.set(tok, for: K.lbToken); Keychain.set(user, for: K.lbUser)
                    self.listenBrainzUser = user; self.library.settings.listenBrainzEnabled = true
                    self.status = "Connected to ListenBrainz as \(user)."
                case .success(nil): self.status = "ListenBrainz did not accept this token."
                case .failure(let e): self.status = "ListenBrainz: \(e.localizedDescription)"
                }
            }
        }
    }

    func disconnectListenBrainz() {
        Keychain.set(nil, for: K.lbToken); Keychain.set(nil, for: K.lbUser)
        listenBrainzUser = nil; library.settings.listenBrainzEnabled = false
    }

    /// Sends due listens (each keeps its original timestamp, so a resend is recognised as a duplicate).
    func flush() {
        guard !flushing, library.history.scrobbleQueue.pendingCount > 0 else { return }
        let s = library.settings
        let lf = s.lastFmEnabled ? lastFm() : nil, sk = Keychain.get(K.lastfmSession)
        let lbTok = s.listenBrainzEnabled ? Keychain.get(K.lbToken) : nil
        guard (lf != nil && sk != nil) || lbTok != nil else { return }
        flushing = true
        var q = library.history.scrobbleQueue
        let http = self.http
        queue.async {
            var reports: [String] = []
            let now = { Int64(Date().timeIntervalSince1970 * 1000) }
            if let lf, let sk {
                let r = ScrobbleDispatcher.flush(&q, service: .lastfm, now: now, batchSize: 50) { lf.scrobble(sessionKey: sk, $0) }
                if r.authFailed { reports.append("Last.fm needs to be connected again.") } else if let e = r.lastError { reports.append("Last.fm: \(e)") }
            }
            if let lbTok {
                let lb = ListenBrainzClient(http: http)
                let r = ScrobbleDispatcher.flush(&q, service: .listenbrainz, now: now, batchSize: 100) { lb.submit(token: lbTok, $0) }
                if r.authFailed { reports.append("ListenBrainz needs to be connected again.") } else if let e = r.lastError { reports.append("ListenBrainz: \(e)") }
            }
            q.prune()
            DispatchQueue.main.async {
                // merge: listens queued meanwhile are kept
                var merged = q
                for item in self.library.history.scrobbleQueue.items where !q.items.contains(where: { $0.id == item.id }) { merged.enqueue(item.scrobble, service: item.service) }
                self.library.history.scrobbleQueue = merged
                self.library.scheduleSave()
                self.status = reports.isEmpty ? nil : reports.joined(separator: " ")
                self.flushing = false
            }
        }
    }

    /// "Now playing" notices (not stored, not retried).
    func nowPlaying(_ t: Track) {
        let s = library.settings
        guard let artist = t.artist ?? t.albumArtist else { return }
        let sc = Scrobble(listenId: UUID().uuidString, artist: artist, track: t.title, album: t.album, albumArtist: t.albumArtist, durationMs: t.durationMs, trackNumber: t.trackNumber, timestampSec: Int64(Date().timeIntervalSince1970))
        let lf = s.lastFmEnabled ? lastFm() : nil, sk = Keychain.get(K.lastfmSession), lb = s.listenBrainzEnabled ? Keychain.get(K.lbToken) : nil
        let http = self.http
        queue.async {
            if let lf, let sk { _ = lf.updateNowPlaying(sessionKey: sk, sc) }
            if let lb { _ = ListenBrainzClient(http: http).playingNow(token: lb, sc) }
        }
    }
}
