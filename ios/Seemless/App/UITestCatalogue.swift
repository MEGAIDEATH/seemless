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
            let q = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            let ids = Set((q["id"] ?? "").split(separator: ",").compactMap { Int($0) })
            let o: [String: Any]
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
            if s.contains("entity=musicArtist") { o = ["results": [person]] }
            else if s.contains("entity=album") { o = ["results": (albums + (q["limit"] == "200" ? [] : [onlyInNew])).map(row)] }
            else if s.contains("entity=song") {
                let new = q["limit"] == "20" || ids.contains(onlyInNew.id) ? [Song(id: 1300, name: "Fresh Paint", album: onlyInNew.id, number: 1)] : []
                o = ["results": (songs + new).filter { ids.contains($0.album) || ids.contains(1) || ids.isEmpty }.map(row)]
            }
            else { o = ["results": [String]()] }
            return (try JSONSerialization.data(withJSONObject: o), 200)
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
