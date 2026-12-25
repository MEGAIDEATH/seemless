import Foundation

// Port of core/scrobble/Scrobbling.kt: eligibility rules, Last.fm 2.0 (signed web auth, now playing,
// batched scrobbles), ListenBrainz (user token, submit-listens) and the retrying dispatcher. No
// credentials are built in: the user supplies their own Last.fm API key/secret and ListenBrainz
// token, which the app keeps in the Keychain.

public enum ScrobbleService: String, Codable, CaseIterable, Sendable {
    case lastfm, listenbrainz
    public var title: String { self == .lastfm ? "Last.fm" : "ListenBrainz" }
}

public struct Scrobble: Codable, Equatable, Sendable {
    public var listenId: String
    public var artist: String
    public var track: String
    public var album: String?
    public var albumArtist: String?
    public var durationMs: Int64
    public var trackNumber: Int?
    /// When playback of the track started (UTC seconds).
    public var timestampSec: Int64
    public init(listenId: String, artist: String, track: String, album: String?, albumArtist: String?, durationMs: Int64, trackNumber: Int?, timestampSec: Int64) {
        self.listenId = listenId; self.artist = artist; self.track = track; self.album = album; self.albumArtist = albumArtist
        self.durationMs = durationMs; self.trackNumber = trackNumber; self.timestampSec = timestampSec
    }
}

/// Both services: longer than 30 s, heard for half its length or 4 minutes. Each seamless loop pass is one listen.
public enum ScrobbleRules {
    public static let minTrackMs: Int64 = 30_000
    public static let maxRequiredMs: Int64 = 240_000
    public static func eligible(durationMs: Int64, listenedMs: Int64) -> Bool {
        durationMs > minTrackMs && listenedMs >= min(durationMs / 2, maxRequiredMs)
    }
    /// Delay before retry `attempt` (1-based): 30 s doubling, at most 6 hours.
    public static func backoffMs(_ attempt: Int) -> Int64 { min(Int64(30_000) << Int64(min(max(attempt - 1, 0), 20)), 6 * 3_600_000) }
}

public enum SubmitResult: Equatable, Sendable {
    case accepted(ignored: Int)
    case retryLater(String)
    case rejected(String)
    case authFailed(String)
}

public struct HttpResult: Sendable { public let code: Int; public let body: String; public init(code: Int, body: String) { self.code = code; self.body = body } }
public struct NetworkError: Error, LocalizedError { public let message: String; public init(_ m: String) { message = m }; public var errorDescription: String? { message } }

public protocol HttpTransport {
    func request(method: String, url: String, headers: [String: String], body: Data?, contentType: String?) throws -> HttpResult
}

private func formEncode(_ s: String) -> String {
    // like java.net.URLEncoder (application/x-www-form-urlencoded)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.*")
    return (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s).replacingOccurrences(of: "%20", with: "+")
}

private func jsonObject(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }

public final class LastFmClient {
    public struct Session: Codable, Equatable, Sendable { public let userName: String; public let key: String }
    public struct ApiError: Error, LocalizedError { public let code: Int; public let message: String; public var errorDescription: String? { message } }

    private let apiKey: String, apiSecret: String, http: HttpTransport, base: String
    public init(apiKey: String, apiSecret: String, http: HttpTransport, base: String = "https://ws.audioscrobbler.com/2.0/") {
        self.apiKey = apiKey; self.apiSecret = apiSecret; self.http = http; self.base = base
    }

    public func getToken() throws -> String {
        guard let t = try call("auth.getToken", [:], post: false)["token"] as? String else { throw NetworkError("Last.fm did not return a token") }
        return t
    }

    public func authURL(token: String) -> String { "https://www.last.fm/api/auth/?api_key=\(formEncode(apiKey))&token=\(formEncode(token))" }

    /// Fails (error 14) until the user has approved the token in the browser.
    public func getSession(token: String) throws -> Session {
        guard let s = try call("auth.getSession", ["token": token], post: false)["session"] as? [String: Any] else { throw NetworkError("Last.fm did not return a session") }
        guard let key = s["key"] as? String else { throw NetworkError("Last.fm session has no key") }
        return Session(userName: s["name"] as? String ?? "", key: key)
    }

    public func updateNowPlaying(sessionKey: String, _ s: Scrobble) -> SubmitResult {
        submit {
            var p = ["sk": sessionKey, "artist": s.artist, "track": s.track]
            if let a = s.album { p["album"] = a }
            if let a = s.albumArtist { p["albumArtist"] = a }
            if s.durationMs > 0 { p["duration"] = String(s.durationMs / 1000) }
            if let n = s.trackNumber { p["trackNumber"] = String(n) }
            _ = try call("track.updateNowPlaying", p, post: true)
            return .accepted(ignored: 0)
        }
    }

    public func scrobble(sessionKey: String, _ batch: [Scrobble]) -> SubmitResult {
        precondition((1...50).contains(batch.count))
        var p = ["sk": sessionKey]
        for (i, s) in batch.enumerated() {
            p["artist[\(i)]"] = s.artist; p["track[\(i)]"] = s.track; p["timestamp[\(i)]"] = String(s.timestampSec)
            if let a = s.album { p["album[\(i)]"] = a }
            if let a = s.albumArtist { p["albumArtist[\(i)]"] = a }
            if s.durationMs > 0 { p["duration[\(i)]"] = String(s.durationMs / 1000) }
            if let n = s.trackNumber { p["trackNumber[\(i)]"] = String(n) }
        }
        return submit {
            let r = try call("track.scrobble", p, post: true)
            let attr = (r["scrobbles"] as? [String: Any])?["@attr"] as? [String: Any]
            let ignored = (attr?["ignored"] as? Int) ?? Int(attr?["ignored"] as? String ?? "") ?? 0
            return .accepted(ignored: ignored)
        }
    }

    private func submit(_ block: () throws -> SubmitResult) -> SubmitResult {
        do { return try block() } catch let e as ApiError {
            switch e.code {
            case 9, 4, 14: return .authFailed(e.message)
            case 11, 16, 29, 8: return .retryLater(e.message)
            default: return .rejected(e.message)
            }
        } catch { return .retryLater(error.localizedDescription) }
    }

    /// md5 of the parameters sorted by name (name then value) followed by the secret.
    public func signature(_ params: [String: String]) -> String {
        var s = ""
        for k in params.keys.sorted() where k != "format" && k != "callback" { s += k + params[k]! }
        s += apiSecret
        return MD5.hex(Array(s.utf8))
    }

    private func call(_ method: String, _ params: [String: String], post: Bool) throws -> [String: Any] {
        var all = params
        all["method"] = method; all["api_key"] = apiKey
        all["api_sig"] = signature(all); all["format"] = "json"
        let form = all.keys.sorted().map { "\(formEncode($0))=\(formEncode(all[$0]!))" }.joined(separator: "&")
        let res = post ? try http.request(method: "POST", url: base, headers: [:], body: Data(form.utf8), contentType: "application/x-www-form-urlencoded; charset=utf-8")
                       : try http.request(method: "GET", url: "\(base)?\(form)", headers: [:], body: nil, contentType: nil)
        let json = jsonObject(res.body)
        if let err = json?["error"] as? Int { throw ApiError(code: err, message: json?["message"] as? String ?? "Last.fm error \(err)") }
        if res.code >= 500 { throw ApiError(code: 16, message: "Last.fm server error \(res.code)") }
        guard res.code < 400, let json else { throw ApiError(code: -res.code, message: "Last.fm HTTP \(res.code)") }
        return json
    }
}

public final class ListenBrainzClient {
    private let http: HttpTransport, base: String, clientVersion: String
    public init(http: HttpTransport, base: String = "https://api.listenbrainz.org", clientVersion: String = "1.2.1") {
        self.http = http; self.base = base; self.clientVersion = clientVersion
    }

    /// User name for a valid token, nil for an invalid one; throws on network errors.
    public func validateToken(_ token: String) throws -> String? {
        let r = try http.request(method: "GET", url: "\(base)/1/validate-token", headers: ["Authorization": "Token \(token)"], body: nil, contentType: nil)
        if r.code >= 500 { throw NetworkError("ListenBrainz server error \(r.code)") }
        guard let o = jsonObject(r.body), o["valid"] as? Bool == true else { return nil }
        return o["user_name"] as? String
    }

    public func playingNow(token: String, _ s: Scrobble) -> SubmitResult { post(token, "playing_now", [s], withTimestamp: false) }

    public func submit(token: String, _ batch: [Scrobble]) -> SubmitResult {
        precondition((1...1000).contains(batch.count))
        return post(token, batch.count == 1 ? "single" : "import", batch, withTimestamp: true)
    }

    public func payload(_ type: String, _ batch: [Scrobble], withTimestamp: Bool) -> Data {
        let items: [[String: Any]] = batch.map { s in
            var info: [String: Any] = ["media_player": "Seemless", "submission_client": "Seemless", "submission_client_version": clientVersion]
            if s.durationMs > 0 { info["duration_ms"] = s.durationMs }
            if let n = s.trackNumber { info["tracknumber"] = n }
            if let a = s.albumArtist { info["release_artist_name"] = a }
            var meta: [String: Any] = ["artist_name": s.artist, "track_name": s.track, "additional_info": info]
            if let a = s.album { meta["release_name"] = a }
            var item: [String: Any] = ["track_metadata": meta]
            if withTimestamp { item["listened_at"] = s.timestampSec }
            return item
        }
        return (try? JSONSerialization.data(withJSONObject: ["listen_type": type, "payload": items], options: [.sortedKeys])) ?? Data()
    }

    private func post(_ token: String, _ type: String, _ batch: [Scrobble], withTimestamp: Bool) -> SubmitResult {
        do {
            let r = try http.request(method: "POST", url: "\(base)/1/submit-listens", headers: ["Authorization": "Token \(token)"],
                                     body: payload(type, batch, withTimestamp: withTimestamp), contentType: "application/json")
            switch r.code {
            case 200...299: return .accepted(ignored: 0)
            case 401: return .authFailed("ListenBrainz rejected the token")
            case 429, 500...: return .retryLater("ListenBrainz HTTP \(r.code)")
            default: return .rejected("ListenBrainz HTTP \(r.code): \(r.body.prefix(200))")
            }
        } catch { return .retryLater(error.localizedDescription) }
    }
}

/// A queued listen. Persisted by the app; `id` is stable.
public struct QueuedScrobble: Codable, Equatable, Sendable {
    public var id: String
    public var service: ScrobbleService
    public var scrobble: Scrobble
    public var attempts: Int
    public var nextAttemptAt: Int64
    public var lastError: String?
    public var state: State
    public enum State: String, Codable, Sendable { case pending, sent, rejected }
    public init(id: String, service: ScrobbleService, scrobble: Scrobble) {
        self.id = id; self.service = service; self.scrobble = scrobble; attempts = 0; nextAttemptAt = 0; state = .pending
    }
}

public struct FlushReport: Equatable, Sendable { public let sent: Int, rejected: Int, retrying: Int, authFailed: Bool, lastError: String? }

/// Persistent queue: one entry per (service, listen); enqueuing the same listen twice is a no-op, so
/// nothing is ever submitted twice. Sending keeps each listen's original timestamp, so a batch that
/// reached the service before a dropped connection is recognised as a duplicate by the service.
public struct ScrobbleQueue: Codable, Equatable, Sendable {
    public private(set) var items: [QueuedScrobble] = []
    public init() {}

    @discardableResult
    public mutating func enqueue(_ s: Scrobble, service: ScrobbleService) -> Bool {
        let id = "\(service.rawValue):\(s.listenId)"
        if items.contains(where: { $0.id == id }) { return false }
        items.append(QueuedScrobble(id: id, service: service, scrobble: s))
        return true
    }

    public func due(_ service: ScrobbleService, now: Int64, limit: Int) -> [QueuedScrobble] {
        Array(items.filter { $0.service == service && $0.state == .pending && $0.nextAttemptAt <= now }.prefix(limit))
    }
    public var pendingCount: Int { items.filter { $0.state == .pending }.count }

    mutating func update(_ ids: [String], _ f: (inout QueuedScrobble) -> Void) {
        let set = Set(ids)
        for i in items.indices where set.contains(items[i].id) { f(&items[i]) }
    }
    /// Sent entries are kept a while (de-duplication), then pruned.
    public mutating func prune(keepSent: Int = 2000) {
        let sent = items.filter { $0.state != .pending }
        if sent.count > keepSent { let drop = Set(sent.prefix(sent.count - keepSent).map(\.id)); items.removeAll { drop.contains($0.id) } }
    }
}

public enum ScrobbleDispatcher {
    public static func flush(_ q: inout ScrobbleQueue, service: ScrobbleService, now: () -> Int64, batchSize: Int, send: ([Scrobble]) -> SubmitResult) -> FlushReport {
        var sent = 0, rejected = 0, retrying = 0
        var lastError: String?
        func retry(_ items: [QueuedScrobble], _ reason: String) {
            let attempts = (items.map(\.attempts).max() ?? 0) + 1
            let next = now() + ScrobbleRules.backoffMs(attempts)
            q.update(items.map(\.id)) { $0.attempts = attempts; $0.nextAttemptAt = next; $0.lastError = reason }
        }
        while true {
            let due = q.due(service, now: now(), limit: batchSize)
            if due.isEmpty { break }
            switch send(due.map(\.scrobble)) {
            case .accepted:
                q.update(due.map(\.id)) { $0.state = .sent }; sent += due.count
            case .rejected(let reason):
                if due.count > 1 {
                    for item in due {
                        switch send([item.scrobble]) {
                        case .accepted: q.update([item.id]) { $0.state = .sent }; sent += 1
                        case .rejected(let r1): q.update([item.id]) { $0.state = .rejected; $0.lastError = r1 }; rejected += 1
                        case .retryLater(let r1): retry([item], r1); retrying += 1; return FlushReport(sent: sent, rejected: rejected, retrying: retrying, authFailed: false, lastError: r1)
                        case .authFailed(let r1): return FlushReport(sent: sent, rejected: rejected, retrying: retrying, authFailed: true, lastError: r1)
                        }
                    }
                } else { q.update(due.map(\.id)) { $0.state = .rejected; $0.lastError = reason }; rejected += due.count }
                lastError = reason
            case .retryLater(let reason):
                retry(due, reason); retrying += due.count
                return FlushReport(sent: sent, rejected: rejected, retrying: retrying, authFailed: false, lastError: reason)
            case .authFailed(let reason):
                return FlushReport(sent: sent, rejected: rejected, retrying: retrying, authFailed: true, lastError: reason)
            }
        }
        return FlushReport(sent: sent, rejected: rejected, retrying: retrying, authFailed: false, lastError: lastError)
    }
}

/// MD5 (RFC 1321) for Last.fm request signatures only — not used for anything security-related.
public enum MD5 {
    private static let s: [UInt32] = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
                                      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21]
    private static let k: [UInt32] = (0..<64).map { UInt32(truncatingIfNeeded: Int64(abs(sin(Double($0 + 1))) * 4_294_967_296.0)) }

    public static func hex(_ message: [UInt8]) -> String {
        var m = message
        let bitLen = UInt64(message.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in 0..<8 { m.append(UInt8(truncatingIfNeeded: bitLen >> (8 * UInt64(i)))) }
        var a0: UInt32 = 0x67452301, b0: UInt32 = 0xefcdab89, c0: UInt32 = 0x98badcfe, d0: UInt32 = 0x10325476
        for chunk in stride(from: 0, to: m.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 { w[i] = UInt32(m[chunk + i * 4]) | UInt32(m[chunk + i * 4 + 1]) << 8 | UInt32(m[chunk + i * 4 + 2]) << 16 | UInt32(m[chunk + i * 4 + 3]) << 24 }
            var a = a0, b = b0, c = c0, d = d0
            for i in 0..<64 {
                var f: UInt32, g: Int
                switch i {
                case 0..<16: f = (b & c) | (~b & d); g = i
                case 16..<32: f = (d & b) | (~d & c); g = (5 * i + 1) % 16
                case 32..<48: f = b ^ c ^ d; g = (3 * i + 5) % 16
                default: f = c ^ (b | ~d); g = (7 * i) % 16
                }
                f = f &+ a &+ k[i] &+ w[g]
                a = d; d = c; c = b
                b = b &+ (f << s[i] | f >> (32 - s[i]))
            }
            a0 = a0 &+ a; b0 = b0 &+ b; c0 = c0 &+ c; d0 = d0 &+ d
        }
        return [a0, b0, c0, d0].flatMap { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }.map { String(format: "%02x", $0) }.joined()
    }
}
