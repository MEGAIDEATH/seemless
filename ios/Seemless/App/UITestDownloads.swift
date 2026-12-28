import Foundation
import SeemlessCore

/// For UI tests only: launched with `-uiTestDownloads`, the catalogue and the download sources are
/// answered from here instead of the internet, with an invented artist and generated tones, so the whole
/// way from a Download button to the song in the library can be tapped through. Never used in normal launches.
enum UITestDownloads {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestDownloads") }

    struct Song { let id: Int; let name: String; let album: Int; let number: Int; var offered = true }
    struct Album { let id: Int; let name: String; let date: String }
    static let artist = "Ada Artist"
    static let albums = [Album(id: 102, name: "New Horizons", date: day(20)), Album(id: 104, name: "First Light - Single", date: day(60)),
                         Album(id: 103, name: "Small Things - EP", date: day(200))]
    private static func day(_ ago: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-ago * 86_400)) }
    static let songs: [Song] = {
        var l = ["First Light", "Open Road", "Harbour", "Paper Boats", "Slow River", "Northern Line", "Quiet Hours", "Homeward"].enumerated().map {
            Song(id: 1000 + $0.offset, name: $0.element, album: 102, number: $0.offset + 1, offered: $0.offset < 6)
        }
        l += ["Pebble", "Thimble", "Button", "Thread"].enumerated().map { Song(id: 1100 + $0.offset, name: $0.element, album: 103, number: $0.offset + 1) }
        l.append(Song(id: 1200, name: "First Light", album: 104, number: 1))
        return l
    }()
    static let seconds = 8.0

    static let http: HTTPFetching = Answers()
    static let services = DownloadServices(catalogue: AppleMusicCatalogService(http: http, cache: nil, country: "US"),
                                           resolver: AudioSourceResolver([AudiusSource(http: http, cache: nil), InternetArchiveSource(http: http, cache: nil, version: "test")]),
                                           credits: MusicMetadataResolver(client: MusicBrainzClient(http: http, cache: nil, limiter: RateLimiter(interval: 0), version: "test")))
    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.default
        c.protocolClasses = [Tones.self]
        return c
    }

    private struct Answers: HTTPFetching {
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
            let s = url.absoluteString
            let q = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            let ids = Set((q["id"] ?? "").split(separator: ",").compactMap { Int($0) })
            let o: [String: Any]
            let person: [String: Any] = ["wrapperType": "artist", "artistId": 1, "artistName": artist]
            let account: [String: Any] = ["id": "ada", "name": artist, "is_verified": true]
            if s.contains("entity=musicArtist") { o = ["results": [person]] }
            else if s.contains("entity=album") { o = ["results": albums.map(row)] }
            else if s.contains("entity=song") { o = ["results": songs.filter { ids.contains($0.album) || ids.contains(1) || ids.isEmpty }.map(row)] }
            else if s.contains("/users/search") { o = ["data": [account]] }
            else if s.contains("/users/ada/tracks") { o = ["data": songs.filter(\.offered).map(offer)] }
            else { o = ["response": ["docs": [String]()]] }
            return (try JSONSerialization.data(withJSONObject: o), 200)
        }
        private func row(_ a: Album) -> [String: Any] {
            ["wrapperType": "collection", "collectionId": a.id, "collectionName": a.name, "artistId": 1, "artistName": artist, "releaseDate": a.date,
             "trackCount": songs.filter { $0.album == a.id }.count, "primaryGenreName": "Test", "collectionViewUrl": "https://music.apple.com/us/album/\(a.id)"]
        }
        private func row(_ t: Song) -> [String: Any] {
            let a = albums.first { $0.id == t.album }!
            return ["wrapperType": "track", "kind": "song", "trackId": t.id, "trackName": t.name, "collectionId": a.id, "collectionName": a.name, "artistId": 1, "artistName": artist,
                    "trackNumber": t.number, "discNumber": 1, "discCount": 1, "trackCount": songs.filter { $0.album == a.id }.count, "trackTimeMillis": Int(seconds * 1000),
                    "releaseDate": a.date, "primaryGenreName": "Test", "trackViewUrl": "https://music.apple.com/us/album/\(a.id)?i=\(t.id)"]
        }
        private func offer(_ t: Song) -> [String: Any] {
            let account: [String: Any] = ["id": "ada", "name": artist, "is_verified": true]
            return ["id": "t\(t.id)", "title": t.name, "duration": Int(seconds), "is_downloadable": true, "is_original_available": true, "orig_filename": "song.wav",
             "user": account]
        }
    }

    /// Sends a tone in small parts, so that the progress can be seen.
    private final class Tones: URLProtocol {
        private var stopped = false
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let d = UITestSeed.tone(seconds: UITestDownloads.seconds, frequency: 330)
            let h = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(d.count)", "Content-Type": "audio/wav"])!
            client?.urlProtocol(self, didReceive: h, cacheStoragePolicy: .notAllowed)
            let thread = RunLoop.current
            let step = d.count / 12 + 1
            func send(_ from: Int) {
                guard !stopped else { return }
                if from >= d.count { client?.urlProtocolDidFinishLoading(self); return }
                client?.urlProtocol(self, didLoad: d.subdata(in: from..<min(from + step, d.count)))
                let t = Timer(timeInterval: 0.25, repeats: false) { _ in send(from + step) }
                thread.add(t, forMode: .common)
            }
            send(0)
        }
        override func stopLoading() { stopped = true }
    }
}
