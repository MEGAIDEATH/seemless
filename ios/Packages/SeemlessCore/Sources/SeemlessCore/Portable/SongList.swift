import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A playlist as a plain list of songs, as other apps read and write it: CSV (Exportify and similar), M3U,
/// XSPF and JSON (JSPF). It names songs and never holds music.
public struct SongList: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String?
        public var isrc: String?
        public var durationMs: Int64?
        public init(title: String, artist: String, album: String? = nil, isrc: String? = nil, durationMs: Int64? = nil) {
            self.title = title; self.artist = artist; self.album = album; self.isrc = isrc; self.durationMs = durationMs
        }
        /// For comparing with the library and asking the catalogue.
        public var item: CatalogueItem {
            var i = CatalogueItem(kind: .track, name: title)
            i.artist = artist; i.album = album; i.durationMs = durationMs
            return i
        }
    }
    public enum Problem: LocalizedError, Equatable {
        case tooLarge, unreadable, noTitles, empty
        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "This file is too large for a song list."
            case .unreadable: return "This file could not be read as a song list."
            case .noTitles: return "This table has no column with song titles."
            case .empty: return "No songs with a title and an artist were found in this file."
            }
        }
    }

    public var name: String
    public var rows: [Row]
    /// Entries without a title or an artist, and those above the limit.
    public var skipped = 0

    public static let maxBytes = 16 << 20, maxRows = 5000
    public static let fileExtensions = ["csv", "tsv", "m3u", "m3u8", "xspf", "jspf", "json"]

    public init(name: String, rows: [Row]) { self.name = name; self.rows = rows }

    // MARK: reading

    /// `fileName` tells the format, and names the list when the file does not.
    public static func read(_ data: Data, fileName: String) throws -> SongList {
        guard data.count <= maxBytes else { throw Problem.tooLarge }
        let file = fileName as NSString
        var r = Reader()
        switch file.pathExtension.lowercased() {
        case "csv", "tsv": try r.csv(text(data))
        case "m3u", "m3u8": r.m3u(text(data))
        case "xspf": try r.xspf(data)
        case "json", "jspf": try r.json(data)
        default: throw Problem.unreadable
        }
        guard !r.rows.isEmpty else { throw Problem.empty }
        var l = SongList(name: clean(r.name) ?? clean(file.deletingPathExtension) ?? "Imported Playlist", rows: r.rows)
        l.skipped = r.skipped
        return l
    }

    private static func text(_ d: Data) -> String {
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]), let s = String(data: d, encoding: .utf16) { return s }
        let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
        return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
    }

    static func clean(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }.prefix(500)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    private struct Reader {
        var name: String?
        var rows: [Row] = []
        var skipped = 0

        mutating func add(_ title: String?, _ artist: String?, _ album: String?, _ isrc: String?, _ ms: Int64?) {
            guard rows.count < SongList.maxRows, let t = SongList.clean(title), let a = SongList.clean(artist) else { skipped += 1; return }
            // "A;B" and "A,B" are how tables write several artists
            let names = a.components(separatedBy: ";").joined(separator: ",").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let code = isrc?.components(separatedBy: CharacterSet(charactersIn: ":/")).last
            rows.append(Row(title: t, artist: names.joined(separator: ", "), album: SongList.clean(album), isrc: TrackMatchingService.code(code),
                            durationMs: ms.flatMap { $0 > 0 ? $0 : nil }))
        }

        // MARK: tables

        private static let columns: [(String, [String])] = [
            ("title", ["track name", "title", "song", "name", "track", "track title", "song name"]),
            ("artist", ["artist name(s)", "artist name", "artist", "artists", "creator", "artist names"]),
            ("album", ["album", "album name", "album title"]), ("isrc", ["isrc", "isrc code"]),
            ("duration", ["track duration (ms)", "duration (ms)", "duration ms", "duration", "length", "time", "track duration"]),
            ("type", ["type", "kind"]),
        ]

        mutating func csv(_ text: String) throws {
            let table = SongList.table(text)
            guard let head = table.first?.map({ $0.lowercased().replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces) }) else { throw Problem.empty }
            var at: [String: Int] = [:]
            for (key, names) in Self.columns { at[key] = head.firstIndex(where: names.contains) }
            guard at["title"] != nil else { throw Problem.noTitles }
            let inMs = at["duration"].map { head[$0].contains("ms") } ?? false
            for r in table.dropFirst() {
                func cell(_ k: String) -> String? { at[k].flatMap { r.indices.contains($0) ? r[$0] : nil } }
                if let t = SongList.clean(cell("type"))?.lowercased(), t != "track", t != "song" { skipped += 1; continue }
                add(cell("title"), cell("artist"), cell("album"), cell("isrc"), cell("duration").flatMap { SongList.milliseconds($0, inMs: inMs) })
            }
        }

        // MARK: M3U

        mutating func m3u(_ text: String) {
            var info: (title: String, artist: String, ms: Int64)?
            for l in text.components(separatedBy: .newlines) {
                let line = l.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                if line.hasPrefix("#PLAYLIST:") { name = String(line.dropFirst(10)) }
                else if line.hasPrefix("#EXTINF:"), let comma = line.firstIndex(of: ",") {
                    // "#EXTINF:215,Artist - Title"
                    let seconds = Int64(line[line.index(line.startIndex, offsetBy: 8)..<comma].prefix { $0.isNumber }) ?? 0
                    let label = String(line[line.index(after: comma)...])
                    if let dash = label.range(of: " - ") { info = (String(label[dash.upperBound...]), String(label[..<dash.lowerBound]), seconds * 1000) }
                } else if !line.hasPrefix("#") {
                    if let i = info { add(i.title, i.artist, nil, nil, i.ms) } else { skipped += 1 }
                    info = nil
                }
            }
        }

        // MARK: JSPF and plain JSON

        mutating func json(_ d: Data) throws {
            guard let top = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw Problem.unreadable }
            let list = top["playlist"] as? [String: Any] ?? top
            name = top["playlist"] as? String ?? list["title"] as? String ?? list["name"] as? String
            for t in (list["track"] ?? list["tracks"]) as? [[String: Any]] ?? [] {
                let several = (t["artists"] as? [String])?.joined(separator: ", ")
                let codes = (t["identifier"] as? [String]) ?? [t["identifier"] as? String].compactMap { $0 }
                add(t["title"] as? String, several ?? t["creator"] as? String ?? t["artist"] as? String, t["album"] as? String,
                    t["isrc"] as? String ?? codes.first { $0.lowercased().contains("isrc") }, ((t["duration_ms"] ?? t["duration"]) as? NSNumber)?.int64Value)
            }
        }

        // MARK: XSPF

        mutating func xspf(_ d: Data) throws {
            let x = XSPF(), p = XMLParser(data: d)
            p.delegate = x
            guard p.parse() else { throw Problem.unreadable }
            name = x.name
            for t in x.tracks { add(t["title"], t["creator"], t["album"], t["identifier"].flatMap { $0.lowercased().contains("isrc") ? $0 : nil }, t["duration"].flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) }
        }
    }

    private final class XSPF: NSObject, XMLParserDelegate {
        var name: String?
        var tracks: [[String: String]] = []
        private var track: [String: String]?
        private var text = ""
        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            text = ""
            if e == "track" { track = [:] }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "track" { if let t = track { tracks.append(t) }; track = nil }
            else if track != nil { if track?[e] == nil { track?[e] = text } }
            else if e == "title", name == nil { name = text }
            text = ""
        }
    }

    /// The cells of a table. The separator is the one the first line has most of; quoted cells may hold it, and line breaks.
    static func table(_ s: String) -> [[String]] {
        let text = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var quoted = false, count: [Character: Int] = [:]
        for c in text { if c == "\n", !quoted { break }; if c == "\"" { quoted.toggle() } else if !quoted, ",;\t|".contains(c) { count[c, default: 0] += 1 } }
        let separator = [",", ";", "\t", "|"].map { Character($0) }.max { count[$0, default: 0] < count[$1, default: 0] } ?? ","
        var rows: [[String]] = [], row: [String] = [], cell = "", inside = false, closed = false
        func end() { if row != [""] { rows.append(row) }; row = [] }
        for c in text {
            if inside {
                if c == "\"" { inside = false; closed = true } else { cell.append(c) }
            } else if c == "\"", cell.isEmpty || closed {
                if closed { cell.append("\"") }   // a doubled quote inside a quoted cell
                inside = true; closed = false
            } else if c == separator || c == "\n" {
                row.append(cell); cell = ""; closed = false
                if c == "\n" { end() }
            } else { cell.append(c) }
        }
        if !cell.isEmpty || !row.isEmpty { row.append(cell); end() }
        return rows
    }

    /// "215000", "215" (seconds), "3:35" or "1:02:03".
    static func milliseconds(_ s: String, inMs: Bool) -> Int64? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let n = Int64(t) { return inMs || n > 10_000 ? n : n * 1000 }
        let p = t.split(separator: ":").map { Int64($0) }
        guard (2...3).contains(p.count), !p.contains(nil) else { return nil }
        return p.compactMap { $0 }.reduce(0) { min($0, 1_000_000) * 60 + min($1, 1_000_000) } * 1000
    }

    // MARK: the library

    /// The library song of every row, where there is one: by ISRC, else title, version, artist and length.
    public func matches(in tracks: [Track]) -> [UUID?] {
        let owned = OwnedSongs(tracks)
        return rows.map { r in owned.find(isrcs: [r.isrc].compactMap { $0 }) ?? owned.find(r.item) }
    }

    // MARK: writing

    public enum Format: String, CaseIterable, Sendable, Identifiable {
        case csv, m3u8, xspf, json, txt
        public var id: String { rawValue }
        public var label: String {
            switch self { case .csv: return "Table (CSV)"; case .m3u8: return "M3U"; case .xspf: return "XSPF"; case .json: return "JSON"; case .txt: return "Text" }
        }
    }

    public static func write(_ tracks: [Track], name: String, as format: Format) throws -> Data {
        func artist(_ t: Track) -> String { t.artist ?? t.albumArtist ?? "Unknown Artist" }
        func isrc(_ t: Track) -> String? { t.download?.isrc ?? t.catalogue?.credits?.isrcs.first }
        func line(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ") }
        let text: String
        switch format {
        case .csv:
            func cell(_ s: String) -> String { s.contains { ",\"\n\r".contains($0) } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
            func number(_ n: Int?) -> String { n.map(String.init) ?? "" }
            let head = ["Track Name", "Artist Name(s)", "Album Name", "Album Artist Name(s)", "Track Number", "Disc Number", "Duration (ms)", "ISRC", "Genres"]
            let rows = tracks.map { t -> [String] in
                [t.title, artist(t), t.album ?? "", t.albumArtist ?? "", number(t.trackNumber), number(t.discNumber), String(t.durationMs), isrc(t) ?? "", t.allGenres.joined(separator: ", ")]
            }
            // the mark at the start makes spreadsheets read accents
            text = "\u{FEFF}" + ([head] + rows).map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        case .m3u8:
            text = "#EXTM3U\n#PLAYLIST:\(line(name))\n" + tracks.map { "#EXTINF:\($0.durationMs / 1000),\(line(artist($0))) - \(line($0.title))\n\(line($0.relativePath ?? $0.title))\n" }.joined()
        case .xspf:
            func esc(_ s: String) -> String {
                // XML has no place for control characters
                String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 && $0.value < 0xFFFE || $0.value > 0xFFFF }))
                    .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            func tag(_ n: String, _ v: String?) -> String { v.map { "      <\(n)>\(esc($0))</\(n)>\n" } ?? "" }
            var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">\n  <title>\(esc(name))</title>\n  <trackList>\n"
            for t in tracks {
                out += "    <track>\n" + tag("identifier", isrc(t).map { "isrc:" + $0 }) + tag("title", t.title) + tag("creator", artist(t)) + tag("album", t.album)
                out += tag("trackNum", t.trackNumber.flatMap { $0 > 0 ? String($0) : nil }) + tag("duration", String(t.durationMs)) + "    </track>\n"
            }
            text = out + "  </trackList>\n</playlist>\n"
        case .json:
            let rows = tracks.map { t -> [String: Any] in
                var o: [String: Any] = ["title": t.title, "creator": artist(t), "duration": t.durationMs]
                o["album"] = t.album; o["trackNum"] = t.trackNumber
                if let c = isrc(t) { o["identifier"] = ["isrc:" + c] }
                return o
            }
            return try JSONSerialization.data(withJSONObject: ["playlist": ["title": name, "track": rows] as [String: Any]], options: [.prettyPrinted, .sortedKeys])
        case .txt:
            text = name + "\n\n" + tracks.enumerated().map { i, t in
                "\(i + 1). \(artist(t)) - \(t.title)" + (t.album.map { " [\($0)]" } ?? "") + String(format: " (%d:%02d)", Int(t.durationMs / 60_000), Int(t.durationMs / 1000 % 60)) + "\n"
            }.joined()
        }
        return Data(text.utf8)
    }
}
