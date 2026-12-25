import XCTest
@testable import SeemlessCore

final class ScrobbleTests: XCTestCase {
    final class FakeHttp: HttpTransport {
        var requests: [(String, String, [String: String], String?)] = []
        var responses: [HttpResult] = []
        var fail = false
        func request(method: String, url: String, headers: [String: String], body: Data?, contentType: String?) throws -> HttpResult {
            requests.append((method, url, headers, body.map { String(decoding: $0, as: UTF8.self) }))
            if fail { throw NetworkError("offline") }
            return responses.isEmpty ? HttpResult(code: 200, body: "{}") : responses.removeFirst()
        }
    }
    private func s(_ id: String, ts: Int64 = 1_700_000_000) -> Scrobble {
        Scrobble(listenId: id, artist: "Björk", track: "Jóga & more", album: "Homogenic", albumArtist: nil, durationMs: 305_000, trackNumber: 3, timestampSec: ts)
    }

    func testMd5Vectors() {
        XCTAssertEqual(MD5.hex([]), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(MD5.hex(Array("The quick brown fox jumps over the lazy dog".utf8)), "9e107d9d372bb6826bd81d3542a419d6")
        XCTAssertEqual(MD5.hex(Array(String(repeating: "a", count: 1000).utf8)), "cabe45dcc9ae5b66ba86600cca6b8ba8")
    }

    func testRules() {
        XCTAssertFalse(ScrobbleRules.eligible(durationMs: 30_000, listenedMs: 30_000))
        XCTAssertTrue(ScrobbleRules.eligible(durationMs: 200_000, listenedMs: 100_000))
        XCTAssertTrue(ScrobbleRules.eligible(durationMs: 1_200_000, listenedMs: 240_000), "4 minutes is always enough")
        XCTAssertEqual(ScrobbleRules.backoffMs(1), 30_000); XCTAssertEqual(ScrobbleRules.backoffMs(3), 120_000); XCTAssertEqual(ScrobbleRules.backoffMs(40), 6 * 3_600_000)
    }

    func testLastFmSignatureAndErrorMapping() {
        let http = FakeHttp()
        let c = LastFmClient(apiKey: "KEY", apiSecret: "SECRET", http: http)
        XCTAssertEqual(c.signature(["method": "auth.getToken", "api_key": "KEY", "format": "json"]), MD5.hex(Array("api_keyKEYmethodauth.getTokenSECRET".utf8)))
        http.responses = [HttpResult(code: 403, body: #"{"error":9,"message":"Invalid session key"}"#)]
        XCTAssertEqual(c.scrobble(sessionKey: "sk", [s("1")]), .authFailed("Invalid session key"))
        http.responses = [HttpResult(code: 503, body: #"{"error":16,"message":"busy"}"#)]
        XCTAssertEqual(c.scrobble(sessionKey: "sk", [s("1")]), .retryLater("busy"))
        http.responses = [HttpResult(code: 200, body: #"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#)]
        XCTAssertEqual(c.scrobble(sessionKey: "sk", [s("1")]), .accepted(ignored: 0))
        let body = http.requests.last!.3!
        XCTAssertTrue(body.contains("artist%5B0%5D=Bj%C3%B6rk")); XCTAssertTrue(body.contains("timestamp%5B0%5D=1700000000"))
        XCTAssertTrue(body.contains("track%5B0%5D=J%C3%B3ga+%26+more"))
        XCTAssertFalse(body.contains("SECRET"), "the secret is never sent")
        http.fail = true
        XCTAssertEqual(c.updateNowPlaying(sessionKey: "sk", s("1")), .retryLater("offline"))
    }

    func testListenBrainzPayloadAndStatus() throws {
        let http = FakeHttp()
        let c = ListenBrainzClient(http: http)
        let json = try JSONSerialization.jsonObject(with: c.payload("import", [s("1"), s("2")], withTimestamp: true)) as! [String: Any]
        XCTAssertEqual(json["listen_type"] as? String, "import")
        let first = (json["payload"] as! [[String: Any]])[0]
        XCTAssertEqual(first["listened_at"] as? Int, 1_700_000_000)
        let meta = first["track_metadata"] as! [String: Any]
        XCTAssertEqual(meta["artist_name"] as? String, "Björk"); XCTAssertEqual(meta["release_name"] as? String, "Homogenic")
        http.responses = [HttpResult(code: 401, body: "")]
        XCTAssertEqual(c.submit(token: "t", [s("1")]), .authFailed("ListenBrainz rejected the token"))
        XCTAssertEqual(http.requests.last!.2["Authorization"], "Token t")
        http.responses = [HttpResult(code: 200, body: #"{"valid":true,"user_name":"me"}"#)]
        XCTAssertEqual(try c.validateToken("t"), "me")
    }

    func testQueueNeverSubmitsTwiceAndRetriesWithBackoff() {
        var q = ScrobbleQueue()
        XCTAssertTrue(q.enqueue(s("a"), service: .lastfm))
        XCTAssertFalse(q.enqueue(s("a"), service: .lastfm), "the same listen is queued once")
        XCTAssertTrue(q.enqueue(s("a"), service: .listenbrainz))
        q.enqueue(s("b"), service: .lastfm); q.enqueue(s("bad"), service: .lastfm)
        var now: Int64 = 1000
        var calls = 0
        let r1 = ScrobbleDispatcher.flush(&q, service: .lastfm, now: { now }, batchSize: 50) { _ in calls += 1; return .retryLater("offline") }
        XCTAssertEqual(r1.retrying, 3); XCTAssertEqual(calls, 1)
        XCTAssertTrue(q.due(.lastfm, now: now + 29_999, limit: 50).isEmpty, "waits for the back-off")
        now += 30_000
        var sentIds: [String] = []
        let r2 = ScrobbleDispatcher.flush(&q, service: .lastfm, now: { now }, batchSize: 50) { batch in
            if batch.count > 1 { return .rejected("one bad") }
            if batch[0].listenId == "bad" { return .rejected("bad data") }
            sentIds += batch.map(\.listenId); return .accepted(ignored: 0)
        }
        XCTAssertEqual(r2.sent, 2); XCTAssertEqual(r2.rejected, 1); XCTAssertEqual(sentIds, ["a", "b"])
        let r3 = ScrobbleDispatcher.flush(&q, service: .lastfm, now: { now }, batchSize: 50) { _ in XCTFail("nothing left to send"); return .accepted(ignored: 0) }
        XCTAssertEqual(r3.sent, 0)
        XCTAssertEqual(q.pendingCount, 1, "only the ListenBrainz copy remains")
        let r4 = ScrobbleDispatcher.flush(&q, service: .listenbrainz, now: { now }, batchSize: 50) { _ in .authFailed("token") }
        XCTAssertTrue(r4.authFailed); XCTAssertEqual(q.pendingCount, 1, "kept for after reconnecting")
    }
}
