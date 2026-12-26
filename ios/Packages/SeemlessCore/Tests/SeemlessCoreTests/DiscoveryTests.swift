import XCTest
@testable import SeemlessCore

/// Recorded-response HTTP: answers by URL substring, counts requests.
final class FakeHTTP: HTTPFetching, @unchecked Sendable {
    var routes: [(String, [(Data, Int)])] = []
    var offline = false
    private(set) var requests: [URL] = []
    private(set) var headers: [[String: String]] = []
    func on(_ contains: String, _ json: String, _ code: Int = 200) { routes.append((contains, [(Data(json.utf8), code)])) }
    func sequence(_ contains: String, _ answers: [(String, Int)]) { routes.append((contains, answers.map { (Data($0.0.utf8), $0.1) })) }
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        requests.append(url); self.headers.append(headers)
        if offline { throw URLError(.notConnectedToInternet) }
        for (i, r) in routes.enumerated() where url.absoluteString.contains(r.0) {
            let a = r.1[0]
            if r.1.count > 1 { routes[i].1.removeFirst() }
            return a
        }
        return (Data("{}".utf8), 404)
    }
}

final class OnlineSourceTests: XCTestCase {
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString)") }
    static let isrcJSON = #"""
    {"recordings":[{"id":"rec-1","title":"Midnight City","length":243000,
      "artist-credit":[{"name":"M83","joinphrase":"","artist":{"id":"art-m83","name":"M83"}}],
      "releases":[{"id":"rel-2","title":"Midnight City (remixes)","date":"2012-02-01","status":"Official","release-group":{"primary-type":"Single","secondary-types":[]}},
                  {"id":"rel-1","title":"Hurry Up, We're Dreaming","date":"2011-10-18","country":"FR","status":"Official","release-group":{"primary-type":"Album","secondary-types":[]}}],
      "genres":[{"name":"synthpop","count":5},{"name":"electronic","count":9}]}]}
    """#
    static let itunesJSON = #"""
    {"resultCount":1,"results":[{"trackId":11,"trackName":"Midnight City","artistName":"M83","collectionName":"Hurry Up, We're Dreaming","primaryGenreName":"Electronic",
      "releaseDate":"2011-08-16T07:00:00Z","artworkUrl100":"https://is1.example/100x100bb.jpg","trackNumber":2,"discNumber":1,"trackTimeMillis":243960}]}
    """#

    func testMusicBrainzIdentifiesItselfRateLimitsAndCaches() async throws {
        let http = FakeHTTP(); http.on("isrc/GBUM71111111", Self.isrcJSON)
        let slept = SleepLog()
        let limiter = RateLimiter(interval: 1.0) { s in await slept.add(s) }
        let mb = MusicBrainzClient(http: http, cache: ResponseCache(directory: tmp()), limiter: limiter, version: "1.2.2")
        let recs = try await mb.recordings(isrc: "GBUM71111111")
        XCTAssertEqual(recs.first?.title, "Midnight City")
        XCTAssertEqual(recs.first?.bestRelease?.title, "Hurry Up, We're Dreaming", "official album preferred over the single")
        XCTAssertEqual(recs.first?.genres.first, "electronic")
        XCTAssertTrue(http.headers[0]["User-Agent"]!.hasPrefix("Seemless/1.2.2 ("))
        _ = try await mb.recordings(isrc: "GBUM71111111")
        XCTAssertEqual(http.requests.count, 1, "the second lookup came from the cache")
        // two different requests back to back: the second waits about a second
        http.on("recording/", #"{"recordings":[]}"#)
        _ = try await mb.searchRecordings(title: "A", artist: nil)
        _ = try await mb.searchRecordings(title: "B", artist: nil)
        let waits = await slept.values
        XCTAssertTrue(waits.contains { $0 > 0.5 }, "rate limit respected: \(waits)")
    }

    func testRetriesOn503AndFallsBackToCacheWhenOffline() async throws {
        let http = FakeHTTP()
        http.sequence("artist/x?", [("{}", 503), ("{}", 503), (#"{"id":"x","name":"X"}"#, 200)])
        let cache = ResponseCache(directory: tmp())
        var g = PoliteGetter(name: "MusicBrainz", http: http, cache: cache, limiter: nil, headers: [:])
        g.backoff = { _ in }
        let mb = MusicBrainzClient(getter: g)
        let a = try await mb.artist(id: "x")
        XCTAssertEqual(a["name"] as? String, "X"); XCTAssertEqual(http.requests.count, 3)
        // offline: the cached answer is used even when old
        http.offline = true
        var g2 = g; g2.maxAge = 0
        let a2 = try await MusicBrainzClient(getter: g2).artist(id: "x")
        XCTAssertEqual(a2["name"] as? String, "X")
        // offline without cache: a clear error
        do { _ = try await MusicBrainzClient(getter: g2).artist(id: "y"); XCTFail() } catch { XCTAssertEqual(error as? OnlineError, .offline("MusicBrainz")) }
        // persistent 503: reported as unavailable
        http.offline = false
        http.on("artist/z?", "{}", 503)
        do { _ = try await MusicBrainzClient(getter: g).artist(id: "z"); XCTFail() } catch { XCTAssertEqual(error as? OnlineError, .unavailable("MusicBrainz", 503)) }
    }

    func testReconcileByISRCKeepsSourcesAndConflicts() async throws {
        let http = FakeHTTP(); http.on("isrc/", Self.isrcJSON); http.on("itunes.apple.com", Self.itunesJSON)
        var g = PoliteGetter(name: "MusicBrainz", http: http, cache: nil, limiter: nil, headers: [:]); g.backoff = { _ in }
        let mb = try await MusicBrainzClient(getter: g).recordings(isrc: "GBUM71111111")
        let it = try await ITunesSearchClient(getter: PoliteGetter(name: "Apple iTunes Search", http: http, cache: nil, limiter: nil, headers: [:])).searchSongs(title: "Midnight City", artist: "M83")
        let shazam = RecognizedMedia(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", genres: ["Electronic"], isrc: "GBUM71111111")
        let r = ReconciledMetadata.reconcile(shazam: shazam, musicBrainz: mb, matchedByISRC: true, iTunes: it)
        XCTAssertFalse(r.uncertain)
        XCTAssertEqual(r.value(.album), "Hurry Up, We're Dreaming"); XCTAssertEqual(r.source(.album), "MusicBrainz")
        XCTAssertEqual(r.value(.year), "2011"); XCTAssertEqual(r.source(.year), "MusicBrainz")
        XCTAssertEqual(r.value(.track), "2"); XCTAssertEqual(r.source(.track), "Apple iTunes")
        XCTAssertEqual(r.musicBrainzArtistId, "art-m83")
        XCTAssertTrue(r.conflicts.isEmpty, "all sources agree: \(r.conflicts)")
    }

    func testUncertainSearchOffersCandidates() {
        func rec(_ id: String, _ album: String, _ score: Int) -> MBRecording {
            MBRecording(id: id, title: "Intro", score: score, lengthMs: nil, credits: [MBArtistCredit(name: "The xx", id: "a", joinPhrase: "")],
                        releases: [MBRelease(id: "r" + id, title: album, date: "2009", country: nil, status: "Official", primaryType: "Album", secondaryTypes: [])], genres: [], isrcs: [])
        }
        let r = ReconciledMetadata.reconcile(shazam: RecognizedMedia(title: "Intro", artist: "The xx"), musicBrainz: [rec("1", "xx", 100), rec("2", "Live", 98)], matchedByISRC: false, iTunes: [])
        XCTAssertTrue(r.uncertain); XCTAssertEqual(r.candidates.count, 2)
    }

    func testManualEditsAreNeverOverwrittenSilently() {
        var t = Track(fileName: "a.flac", title: "midnight city", artist: "M83", album: nil, durationMs: 1, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        t.originalTags = t.tagSnapshot
        t.genre = "My Genre"; t.libraryOnlyFields = ["genre"]          // the user typed this
        let m = ReconciledMetadata(fields: [
            FieldCandidates(field: .album, values: [("Hurry Up, We're Dreaming", "MusicBrainz")], chosen: ("Hurry Up, We're Dreaming", "MusicBrainz")),
            FieldCandidates(field: .genre, values: [("Electronic", "Shazam")], chosen: ("Electronic", "Shazam")),
            FieldCandidates(field: .title, values: [("Midnight City", "Shazam")], chosen: ("Midnight City", "Shazam")),
        ], musicBrainzRecordingId: nil, musicBrainzArtistId: nil, uncertain: false, candidates: [])
        let ps = MetadataApplication.proposals(for: t, from: m)
        XCTAssertNil(ps.first { $0.field == .title }, "same title apart from case: nothing to change")
        XCTAssertEqual(ps.first { $0.field == .album }?.selected, true, "empty field: proposed and ticked")
        let g = ps.first { $0.field == .genre }!
        XCTAssertTrue(g.editedByUser); XCTAssertFalse(g.selected, "the user's own genre is only offered, unticked")
        let (snap, prov) = MetadataApplication.apply(ps, to: t)
        XCTAssertEqual(snap.album, "Hurry Up, We're Dreaming"); XCTAssertEqual(snap.genre, "My Genre")
        XCTAssertEqual(prov, ["album": "MusicBrainz"])
    }

    func testRecognitionFindsExistingSongsInsteadOfDuplicating() {
        let lib = [Track(fileName: "1", title: "Midnight City (feat. Someone)", artist: "M83", durationMs: 1, format: "FLAC", sampleRate: 1, channels: 1, fileSize: 1),
                   Track(fileName: "2", title: "Other", artist: "M83", durationMs: 1, format: "FLAC", sampleRate: 1, channels: 1, fileSize: 1)]
        XCTAssertEqual(RecognitionMatcher.localMatches(title: "Midnight City", artist: "M83", in: lib).map(\.fileName), ["1"])
        XCTAssertTrue(RecognitionMatcher.localMatches(title: "Midnight City", artist: "Someone Else", in: lib).isEmpty)
    }

    func testArtistProfileFromMusicBrainzAndWikipedia() async throws {
        let artist = #"""
        {"id":"art-m83","name":"M83","type":"Group","country":"FR","area":{"name":"France"},"disambiguation":"",
         "life-span":{"begin":"2001","ended":false},
         "genres":[{"name":"shoegaze","count":3},{"name":"electronic","count":10}],"tags":[{"name":"dream pop","count":4},{"name":"seen live","count":1}],
         "relations":[{"type":"official homepage","target-type":"url","url":{"resource":"https://ilovem83.com"}},
                      {"type":"wikidata","target-type":"url","url":{"resource":"https://www.wikidata.org/wiki/Q1052139"}},
                      {"type":"social network","target-type":"url","url":{"resource":"https://www.instagram.com/m83"}},
                      {"type":"member of band","direction":"backward","target-type":"artist","artist":{"name":"Anthony Gonzalez"},"begin":"2001","ended":false},
                      {"type":"member of band","direction":"backward","target-type":"artist","artist":{"name":"Nicolas Fromageau"},"begin":"2001","end":"2004","ended":true}]}
        """#
        let rgs = #"{"release-groups":[{"title":"Hurry Up, We're Dreaming","primary-type":"Album","first-release-date":"2011-10-18"},{"title":"Dead Cities","primary-type":"Album","first-release-date":"2003-04-01"}]}"#
        let http = FakeHTTP()
        http.on("artist/?fmt=json", #"{"artists":[{"id":"art-m83","name":"M83","score":100}]}"#)
        http.on("artist/art-m83?", artist)
        http.on("release-group?", rgs)
        http.on("wikidata.org", #"{"entities":{"Q1052139":{"sitelinks":{"enwiki":{"title":"M83 (band)"}}}}}"#)
        http.on("wikipedia.org/api/rest_v1/page/summary/M83_%28band%29", #"{"title":"M83 (band)","type":"standard","extract":"M83 is a French electronic music project.","content_urls":{"desktop":{"page":"https://en.wikipedia.org/wiki/M83_(band)"}}}"#)
        func g(_ n: String) -> PoliteGetter { var x = PoliteGetter(name: n, http: http, cache: nil, limiter: nil, headers: [:]); x.backoff = { _ in }; return x }
        let fetcher = ArtistInfoFetcher(musicBrainz: MusicBrainzClient(getter: g("MusicBrainz")), wikipedia: WikipediaClient(getter: g("Wikipedia")))
        let p = try await fetcher.fetch(name: "M83", key: "m83")
        XCTAssertEqual(p.genres.prefix(3), ["electronic", "shoegaze", "dream pop"], "genres by votes, single-vote tags dropped")
        XCTAssertEqual(p.members.map(\.name), ["Anthony Gonzalez"]); XCTAssertEqual(p.formerMembers.map(\.name), ["Nicolas Fromageau"])
        XCTAssertEqual(p.activeYears, "2001 – present")
        XCTAssertEqual(p.discography.map(\.title), ["Dead Cities", "Hurry Up, We're Dreaming"])
        XCTAssertEqual(p.links.map(\.kind), ["Official website", "Instagram"])
        XCTAssertEqual(p.summary?.extract, "M83 is a French electronic music project.")
        XCTAssertEqual(p.sources, ["MusicBrainz", "Wikipedia"]); XCTAssertFalse(p.uncertain)
        // stored and read back
        var store = ArtistProfileStore(); store.profiles["m83"] = p
        let f = tmp().appendingPathExtension("json"); try store.save(f)
        XCTAssertEqual(ArtistProfileStore.load(f), store)
    }
}

actor SleepLog { var values: [TimeInterval] = []; func add(_ v: TimeInterval) { values.append(v) } }

final class MixEngineTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func track(_ title: String, _ artist: String, genre: String?, fav: Bool = false, plays: Int = 0, skips: Int = 0, addedDaysAgo: Double = 200) -> Track {
        var t = Track(fileName: title, title: title, artist: artist, album: artist + " LP", genre: genre, durationMs: 200_000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1,
                      addedAt: now.addingTimeInterval(-addedDaysAgo * 86_400))
        t.favorite = fav; t.playCount = plays; t.skipCount = skips
        return t
    }
    private func listens(_ t: Track, _ n: Int, daysAgo: Double = 2, skipped: Bool = false, hour: Int = 23) -> [ListenRecord] {
        (0..<n).map { i in
            let start = Int64((now.timeIntervalSince1970 - daysAgo * 86_400) * 1000) - Int64(i) * 3_600_000
            let dayStart = start - (start % 86_400_000) + Int64(hour) * 3_600_000 - Int64(i) * 60_000
            return ListenRecord(trackKey: t.title, title: t.title, artist: t.artist, album: t.album, albumArtist: nil, genre: t.genre, startedAt: dayStart, utcOffsetSeconds: 0,
                                listenedMs: skipped ? 5_000 : 200_000, durationMs: 200_000, completed: !skipped, skipped: skipped, localTrackId: t.id)
        }
    }
    private func library() -> (tracks: [Track], history: [ListenRecord]) {
        var ts: [Track] = [], h: [ListenRecord] = []
        for i in 0..<15 { let t = track("Synth \(i)", "Neon Artist \(i % 4)", genre: "Synthwave", plays: 5); ts.append(t); h += listens(t, 4) }
        for i in 0..<12 { let t = track("Rock \(i)", "Rock Band \(i % 3)", genre: "Alternative Rock", plays: 1); ts.append(t); h += listens(t, 1) }
        for i in 0..<7 { ts.append(track("Jazz \(i)", "Jazz Trio", genre: "Jazz")) }
        for i in 0..<3 { ts.append(track("Jazz Fav \(i)", "Fav Artist \(i)", genre: "Jazz", fav: true)) }
        let skipped = track("Skipped Synth", "Neon Artist 0", genre: "Synthwave", plays: 1, skips: 9)
        ts.append(skipped); h += listens(skipped, 6, skipped: true)
        return (ts, h)
    }

    func testFrequentListeningFavouritesAndSkipsShapeTheMixes() {
        let (ts, h) = library()
        let feed = MixEngine.feed(.init(tracks: ts, history: h, now: now, calendar: Calendar(identifier: .gregorian)))
        let daily = feed.mixes.first { $0.kind == .daily }!
        let titles = Set(daily.trackIds.compactMap { id in ts.first { $0.id == id }?.title })
        XCTAssertTrue(titles.contains { $0.hasPrefix("Synth") }, "most played artists appear")
        XCTAssertTrue(titles.contains { $0.hasPrefix("Jazz Fav") }, "favourites appear")
        XCTAssertFalse(titles.contains("Skipped Synth"), "a song skipped nine times out of ten is left out")
        let genres = feed.mixes.filter { $0.kind == .genre }
        XCTAssertEqual(genres.first?.id, "genre:electronic", "the most listened family first")
        for m in feed.mixes { XCTAssertEqual(Set(m.trackIds).count, m.trackIds.count, "no duplicates in \(m.title)") }
    }

    func testNamesComeFromTheContents() {
        let (ts, h) = library()
        let feed = MixEngine.feed(.init(tracks: ts, history: h, now: now, calendar: Calendar(identifier: .gregorian)))
        let electronic = feed.mixes.first { $0.id == "genre:electronic" }!
        let fam = MixEngine.families.first { $0.id == "electronic" }!
        let words = electronic.title.split(separator: " ").map(String.init)
        XCTAssertTrue(fam.nouns.contains(words.last!), "\(electronic.title) uses electronic words")
        XCTAssertTrue(words.first == "Midnight" || fam.prefixes.contains(words.first!), "night-time listening shows in the name: \(electronic.title)")
        XCTAssertTrue(electronic.subtitle.contains("electronic"))
        let rock = feed.mixes.first { $0.id == "genre:rock" }
        if let rock { XCTAssertTrue(MixEngine.families.first { $0.id == "rock" }!.nouns.contains(String(rock.title.split(separator: " ").last!))) }
    }

    func testReproducibleAndStableNamesExclusionsAndCustomNames() {
        let (ts, h) = library()
        let cal = Calendar(identifier: .gregorian)
        let a = MixEngine.feed(.init(tracks: ts, history: h, now: now, calendar: cal))
        let b = MixEngine.feed(.init(tracks: ts.shuffled(), history: h.shuffled(), now: now.addingTimeInterval(3600), calendar: cal))
        XCTAssertEqual(a.mixes.map(\.trackIds), b.mixes.map(\.trackIds), "same day, same inputs: same mixes")
        XCTAssertEqual(a.mixes.map(\.title), b.mixes.map(\.title))
        // the user's choices
        var prefs = ForYouPreferences()
        MixEngine.remember(a, in: &prefs)
        prefs.states["daily", default: .init()].customTitle = "My Evening Mix"
        prefs.excludedArtistKeys = ["neon artist 1"]
        let synth3 = ts.first { $0.title == "Synth 3" }!
        prefs.excludedTrackIds = [synth3.id]
        prefs.states["rediscover", default: .init()].removed = true
        let c = MixEngine.feed(.init(tracks: ts, history: h, preferences: prefs, now: now, calendar: cal))
        XCTAssertEqual(c.mixes.first { $0.kind == .daily }?.title, "My Evening Mix")
        let all = Set(c.mixes.flatMap(\.trackIds))
        XCTAssertFalse(all.contains(synth3.id))
        XCTAssertFalse(ts.filter { $0.artist == "Neon Artist 1" }.contains { all.contains($0.id) })
        XCTAssertNil(c.mixes.first { $0.id == "rediscover" })
        // a small change keeps the name; the next day the daily mix changes but its name stays unless the contents change a lot
        let e = c.mixes.first { $0.id == "genre:electronic" }!, ea = a.mixes.first { $0.id == "genre:electronic" }!
        XCTAssertEqual(e.generatedTitle, ea.generatedTitle, "an exclusion is not a material change")
        let nextDay = MixEngine.feed(.init(tracks: ts, history: h, now: now.addingTimeInterval(86_400), calendar: cal))
        XCTAssertNotEqual(nextDay.mixes.first { $0.kind == .daily }?.trackIds, a.mixes.first { $0.kind == .daily }?.trackIds, "a new daily mix each day")
    }

    func testNoHistoryNoInventedMixes() {
        let ts = (0..<20).map { track("S\($0)", "A\($0)", genre: nil) }
        let feed = MixEngine.feed(.init(tracks: ts, history: [], now: now))
        XCTAssertNotNil(feed.note)
        XCTAssertTrue(feed.mixes.allSatisfy { $0.kind != .onRepeat && $0.kind != .genre && $0.kind != .rediscover })
        var off = ForYouPreferences(); off.enabled = false
        XCTAssertTrue(MixEngine.feed(.init(tracks: ts, history: [], preferences: off, now: now)).mixes.isEmpty, "can be turned off")
    }
}
