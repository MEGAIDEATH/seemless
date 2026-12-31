import Foundation
import SeemlessCore

/// For UI tests only: launched with `-uiTestCatalogue`, the catalogue is answered from
/// here instead of the internet, with an invented artist. Never used in normal launches.
enum UITestCatalogue {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestCatalogue") }

    struct Song { let id: Int; let name: String; let album: Int; let number: Int }
    struct Album { let id: Int; let name: String; let date: String }
    static let artist = "Ada Artist"
    static let albums = [Album(id: 102, name: "New Horizons", date: day(20)), Album(id: 104, name: "First Light - Single", date: day(60)),
                         Album(id: 103, name: "Small Things - EP", date: day(200))]
    /// Only New's questions are answered with this one, like a release that a profile's kept answer does not have yet.
    static let onlyInNew = Album(id: 105, name: "Fresh Paint - Single", date: day(5))
    private static func day(_ ago: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-ago * 86_400)) }
    static let songs: [Song] = {
        var l = ["First Light", "Open Road", "Harbour", "Paper Boats", "Slow River", "Northern Line", "Quiet Hours", "Homeward"].enumerated().map {
            Song(id: 1000 + $0.offset, name: $0.element, album: 102, number: $0.offset + 1)
        }
        l += ["Pebble", "Thimble", "Button", "Thread"].enumerated().map { Song(id: 1100 + $0.offset, name: $0.element, album: 103, number: $0.offset + 1) }
        l.append(Song(id: 1200, name: "First Light", album: 104, number: 1))
        return l
    }()
    static let seconds = 8.0

    /// Stands for any artist at the services that compare what people listen to, which then name these.
    static let listener = "22222222-2222-4222-8222-222222222222"
    static let neighbours = ["Nora Near", "Otto Orbit", "Pia Parallel", "Quinn Quartz", "Rae River", "Sol Satellite", "Tess Tandem", "Uma Umbra"]

    static let http: HTTPFetching = Answers()
    private struct Answers: HTTPFetching {
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
            let s = url.absoluteString
            if let a = motion(url) { return a }
            let q = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            let ids = Set((q["id"] ?? "").split(separator: ",").compactMap { Int($0) })
            let o: [String: Any]
            if url.path.hasSuffix("/playlists.json") {
                let l = ["Test Hits", "Test Calm"].enumerated().map { ["id": "pl.test\($0.offset)", "name": $0.element, "url": "https://music.apple.com/us/playlist/x/pl.test\($0.offset)"] }
                return (try JSONSerialization.data(withJSONObject: ["feed": ["results": l]]), 200)
            }
            if url.path == "/lookup", ids.contains(11000), ids.contains(19001) {
                let l = [(11000, "First Light"), (19001, "Alpha One"), (11002, "Harbour")].map { id, name -> [String: Any] in
                    ["wrapperType": "track", "kind": "song", "trackId": id, "trackName": name, "artistId": 1, "artistName": artist, "collectionId": 102, "collectionName": "New Horizons", "trackTimeMillis": id == 19001 ? 3000 : 200_000,
                     "previewUrl": "https://audio-ssl.itunes.apple.com/test.m4a"]
                }
                return (try JSONSerialization.data(withJSONObject: ["results": l]), 200)
            }
            let person: [String: Any] = ["wrapperType": "artist", "artistId": 1, "artistName": artist]
            if s.contains("similar-artists") {
                let l = neighbours.enumerated().map { ["name": $0.element, "artist_mbid": String(format: "11111111-1111-4111-8111-%012d", $0.offset), "score": 100 - $0.offset] as [String: Any] }
                return (try JSONSerialization.data(withJSONObject: l), 200)
            }
            if let term = q["term"], let n = neighbours.firstIndex(of: term), s.contains("entity=musicArtist") {
                return (try JSONSerialization.data(withJSONObject: ["results": [["wrapperType": "artist", "artistId": 500 + n, "artistName": term] as [String: Any]]]), 200)
            }
            if s.contains("entity=song"), let id = ids.first, neighbours.indices.contains(id - 500) {
                let rows = ["Afterglow", "Longitude", "Paper Moon", "Second Sun"].enumerated().map { k, name -> [String: Any] in
                    ["wrapperType": "track", "kind": "song", "trackId": id * 10 + k, "trackName": name, "collectionId": id * 10 + k, "collectionName": name + " - Single", "artistId": id,
                     "artistName": neighbours[id - 500], "trackTimeMillis": 200_000, "releaseDate": albums[0].date, "primaryGenreName": "Test"]
                }
                return (try JSONSerialization.data(withJSONObject: ["results": rows]), 200)
            }
            // the first album of the test library, for Auto Fix Tags and Animated Artwork
            if (s.contains("entity=album") && q["term"]?.hasPrefix("Alpha Album") == true) || (s.contains("entity=song") && ids == [900]) {
                let album: [String: Any] = ["wrapperType": "collection", "collectionId": 900, "collectionName": "Alpha Album", "artistId": 1, "artistName": artist, "releaseDate": albums[0].date, "trackCount": 2, "primaryGenreName": "Electronic"]
                let rows = ["Alpha One", "Alpha Two"].enumerated().map { n, name -> [String: Any] in
                    album.merging(["wrapperType": "track", "kind": "song", "trackId": 9001 + n, "trackName": name, "trackNumber": n + 1, "discNumber": 1, "discCount": 1, "trackTimeMillis": 3000]) { _, b in b }
                }
                return (try JSONSerialization.data(withJSONObject: ["results": [album] + (s.contains("entity=song") ? rows : [])]), 200)
            }
            if s.contains("entity=musicArtist") { o = ["results": [person]] }
            else if s.contains("entity=album") { o = ["results": (albums + (q["limit"] == "200" ? [] : [onlyInNew])).map(row)] }
            else if s.contains("entity=song") {
                let new = q["limit"] == "20" || ids.contains(onlyInNew.id) ? [Song(id: 1300, name: "Fresh Paint", album: onlyInNew.id, number: 1)] : []
                o = ["results": (songs + new).filter { ids.contains($0.album) || ids.contains(1) || ids.isEmpty }.map(row)]
            }
            else { o = ["results": [String]()] }
            return (try JSONSerialization.data(withJSONObject: o), 200)
        }
        /// The public page of an album or artist and the clip it names, as at Apple.
        private func motion(_ u: URL) -> (Data, Int)? {
            func text(_ s: String) -> (Data, Int) { (Data(s.utf8), 200) }
            if u.host == "music.apple.com" {
                if u.path.contains("/playlist/pl.test") {
                    let songs = [11000, 19001, 11002].map { #""https://music.apple.com/us/song/x/\#($0)""# }.joined(separator: ",")
                    return text(#"<script>[\#(songs)]</script>{"motionDetailSquare":{"previewFrame":{},"video":"https://mvod.itunes.apple.com/test/clip_default.m3u8"}}"#)
                }
                let key = u.path.hasSuffix("/album/900") ? "motionDetailSquare" : u.path.hasSuffix("/artist/1") ? "motionArtistSquare1x1" : nil
                return key.map { text(#"{"\#($0)":{"previewFrame":{},"video":"https://mvod.itunes.apple.com/test/clip_default.m3u8"}}"#) } ?? (Data(), 404)
            }
            guard u.host == "mvod.itunes.apple.com" else { return nil }
            if u.lastPathComponent == "clip_default.m3u8" { return text("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=360x360,CODECS=\"avc1.64001f\"\nclip.m3u8\n") }
            if u.pathExtension == "m3u8" { return text("#EXTM3U\n#EXT-X-MAP:URI=\"clip.mp4\",BYTERANGE=\"100@0\"\n#EXTINF:2,\n#EXT-X-BYTERANGE:\(UITestSeed.clip.count - 100)\nclip.mp4\n#EXT-X-ENDLIST\n") }
            return (UITestSeed.clip, 200)
        }
        private func row(_ a: Album) -> [String: Any] {
            ["wrapperType": "collection", "collectionId": a.id, "collectionName": a.name, "artistId": 1, "artistName": artist, "releaseDate": a.date,
             "trackCount": max(1, songs.filter { $0.album == a.id }.count), "primaryGenreName": "Test", "collectionViewUrl": "https://music.apple.com/us/album/\(a.id)"]
        }
        private func row(_ t: Song) -> [String: Any] {
            let a = albums.first { $0.id == t.album } ?? onlyInNew
            return ["wrapperType": "track", "kind": "song", "trackId": t.id, "trackName": t.name, "collectionId": a.id, "collectionName": a.name, "artistId": 1, "artistName": artist,
                    "trackNumber": t.number, "discNumber": 1, "discCount": 1, "trackCount": max(1, songs.filter { $0.album == a.id }.count), "trackTimeMillis": Int(seconds * 1000),
                    "releaseDate": a.date, "primaryGenreName": "Test", "trackViewUrl": "https://music.apple.com/us/album/\(a.id)?i=\(t.id)"]
        }
    }
}
