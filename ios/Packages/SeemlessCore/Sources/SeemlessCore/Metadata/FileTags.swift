import Foundation

/// Reads the tags of MP3 (ID3v2.2 to 2.4, ID3v1), MP4/M4A, WAV and AIFF files. AVFoundation's common metadata has no
/// track or disc number, album artist or original date, so Seemless reads the tags themselves. Artwork and lyrics
/// of these files still come from AVFoundation; malformed tags are skipped, never fatal.
public enum FileTags {
    /// The tags, or nil when the file is of another kind or has none.
    public static func read(url: URL) -> TrackTags? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = Int((try? h.seekToEnd()) ?? 0)
        guard let head = bytes(h, 0, 12), head.count == 12 else { return nil }
        if text(head[0..<3]) == "ID3" || (head[0] == 0xFF && head[1] & 0xE0 == 0xE0) {
            var t = id3(h, at: 0) ?? TrackTags()
            if let old = id3v1(h, size) { t.fill(from: old) }
            return t == TrackTags() ? nil : t
        }
        if text(head[4..<8]) == "ftyp" { return MP4.read(h, size) }
        let form = text(head[8..<12])
        if text(head[0..<4]) == "RIFF", form == "WAVE" { return chunks(h, size, bigEndian: false) }
        if text(head[0..<4]) == "FORM", form == "AIFF" || form == "AIFC" { return chunks(h, size, bigEndian: true) }
        return nil
    }

    static func bytes(_ h: FileHandle, _ offset: Int, _ count: Int) -> [UInt8]? {
        guard count >= 0, (try? h.seek(toOffset: UInt64(max(0, offset)))) != nil else { return nil }
        return (try? h.read(upToCount: count)).map { [UInt8]($0) }
    }
    static func text<S: Sequence>(_ b: S) -> String where S.Element == UInt8 { String(decoding: Array(b), as: UTF8.self) }
    static func be32<C: RandomAccessCollection>(_ b: C) -> Int where C.Element == UInt8 { b.prefix(4).reduce(0) { $0 << 8 | Int($1) } }

    // MARK: ID3

    static func id3(_ h: FileHandle, at offset: Int) -> TrackTags? {
        guard let head = bytes(h, offset, 10), head.count == 10, text(head[0..<3]) == "ID3", (2...4).contains(head[3]) else { return nil }
        let size = TagWriter.Id3.syncsafe(head, 6)
        // enough for every text frame: they come before the pictures, and a picture is skipped by its length
        guard size > 0, size < 64 << 20, let body = bytes(h, offset + 10, size) else { return nil }
        return id3(body: body, version: Int(head[3]), flags: Int(head[5]))
    }

    static func id3(body raw: [UInt8], version v: Int, flags: Int) -> TrackTags {
        var body = raw
        if v < 4, flags & 0x80 != 0 { body = desync(body) }
        var p = 0
        if v >= 3, flags & 0x40 != 0, body.count >= 4 { p = v == 4 ? TagWriter.Id3.syncsafe(body, 0) : 4 + be32(body[0..<4]) }
        let idLength = v == 2 ? 3 : 4, header = v == 2 ? 6 : 10
        var t = TrackTags(), tyer: String?, tdat: String?, tdrc: String?
        while p + header <= body.count, body[p] != 0 {
            let id = text(body[p..<p + idLength])
            var len: Int, frameFlags = 0
            if v == 2 { len = Int(body[p + 3]) << 16 | Int(body[p + 4]) << 8 | Int(body[p + 5]) }
            else {
                len = v == 4 ? TagWriter.Id3.syncsafe(body, p + 4) : be32(body[(p + 4)..<(p + 8)])
                frameFlags = Int(body[p + 9])
                // iTunes once wrote plain sizes into version 2.4 tags
                if v == 4, len > 127, !starts(body, p + header + len), starts(body, p + header + be32(body[(p + 4)..<(p + 8)])) { len = be32(body[(p + 4)..<(p + 8)]) }
            }
            p += header
            guard len > 0, p + len <= body.count else { break }
            var f = Array(body[p..<p + len])
            p += len
            if v == 4 {
                if frameFlags & 0x0C != 0 { continue }            // compressed or encrypted
                if frameFlags & 0x01 != 0, f.count > 4 { f.removeFirst(4) }
                if frameFlags & 0x02 != 0 { f = desync(f) }
            } else if v == 3, frameFlags & 0xC0 != 0 { continue }
            guard id.hasPrefix("T") else { continue }
            let s = string(f)
            guard let first = s.split(separator: "\0").first.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }), !first.isEmpty else { continue }
            switch id {
            case "TIT2", "TT2": t.title = t.title ?? first
            case "TPE1", "TP1": t.artist = t.artist ?? s.split(separator: "\0").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " / ")
            case "TALB", "TAL": t.album = t.album ?? first
            case "TPE2", "TP2": t.albumArtist = t.albumArtist ?? first
            case "TCOM", "TCM": t.composer = t.composer ?? first
            case "TCON", "TCO": t.add(genres: Genres.fromID3(s))
            case "TRCK", "TRK": let n = TrackTags.numbers(first); t.trackNumber = t.trackNumber ?? n.0; t.trackTotal = t.trackTotal ?? n.1
            case "TPOS", "TPA": let n = TrackTags.numbers(first); t.discNumber = t.discNumber ?? n.0; t.discTotal = t.discTotal ?? n.1
            case "TYER", "TYE": tyer = tyer ?? first
            case "TDAT", "TDA": tdat = tdat ?? first     // DDMM
            case "TDRC": tdrc = tdrc ?? first
            case "TDRL": t.dates.release = SongDates.normalize(first)
            case "TDOR", "TORY", "TOR": t.apply(named: "ORIGINALDATE", first)
            case "TXXX", "TXX":
                let parts = s.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 { t.apply(named: String(parts[0]), String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\0 \n\r"))) }
            default: break
            }
        }
        var date = SongDates.normalize(tyer)
        if let y = date, y.count == 4, let d = tdat, d.count == 4, d.allSatisfy(\.isASCIIDigit) { date = SongDates.normalize("\(y)-\(d.suffix(2))-\(d.prefix(2))") }
        date = SongDates.normalize(tdrc) ?? date
        // TDRC is "recording time" in the standard, yet taggers write the release into it; only next to a separate
        // release time that differs is it taken at its word
        if let r = t.dates.release { if let d = date, d.prefix(4) < r.prefix(4) { t.dates.recorded = t.dates.recorded ?? d } } else { t.dates.release = date }
        t.year = SongDates.year(t.dates.release ?? date)
        return t
    }

    private static func starts(_ b: [UInt8], _ p: Int) -> Bool {
        if p == b.count { return true }
        guard p + 4 <= b.count else { return false }
        return b[p] == 0 || b[p..<p + 4].allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }
    }
    private static func desync(_ b: [UInt8]) -> [UInt8] {
        var o: [UInt8] = []; o.reserveCapacity(b.count)
        var i = 0
        while i < b.count { o.append(b[i]); i += b[i] == 0xFF && i + 1 < b.count && b[i + 1] == 0 ? 2 : 1 }
        return o
    }
    /// A text frame: an encoding byte, then text; several values are separated by zero characters.
    private static func string(_ f: [UInt8]) -> String {
        guard let e = f.first else { return "" }
        let b = f.dropFirst()
        switch e {
        case 1, 2:
            var out = "", little = false, units: [UInt16] = []
            var i = b.startIndex
            while i + 1 < b.endIndex {
                let x = b[i], y = b[i + 1]; i += 2
                // each value may begin with its own byte order mark
                if units.isEmpty, x == 0xFF, y == 0xFE { little = true; continue }
                if units.isEmpty, x == 0xFE, y == 0xFF { little = false; continue }
                let u = little ? UInt16(y) << 8 | UInt16(x) : UInt16(x) << 8 | UInt16(y)
                if u == 0 { out += String(decoding: units, as: UTF16.self) + "\0"; units = [] } else { units.append(u) }
            }
            return out + String(decoding: units, as: UTF16.self)
        case 3: return String(decoding: b, as: UTF8.self)
        default: return latin(b)
        }
    }
    /// Latin 1, unless the bytes are clearly UTF-8 with a wrong label.
    private static func latin<C: Collection>(_ b: C) -> String where C.Element == UInt8 {
        if b.contains(where: { $0 >= 0x80 }), let s = String(bytes: b, encoding: .utf8) { return s }
        return String(String.UnicodeScalarView(b.map { Unicode.Scalar($0) }))
    }

    private static func id3v1(_ h: FileHandle, _ size: Int) -> TrackTags? {
        guard size >= 128, let b = bytes(h, size - 128, 128), b.count == 128, text(b[0..<3]) == "TAG" else { return nil }
        func field(_ r: Range<Int>) -> String? {
            let s = latin(b[r].prefix { $0 != 0 }).trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
        var t = TrackTags()
        t.title = field(3..<33); t.artist = field(33..<63); t.album = field(63..<93)
        t.dates.release = SongDates.normalize(field(93..<97)); t.year = SongDates.year(t.dates.release)
        if b[125] == 0, b[126] != 0 { t.trackNumber = Int(b[126]) }
        if Genres.id3.indices.contains(Int(b[127])), b[127] != 0 || t.title != nil && b[127] != 0 { t.add(genres: [Genres.id3[Int(b[127])]]) }
        return t
    }

    // MARK: WAV and AIFF

    /// An "ID3 " chunk, and in WAV the LIST INFO chunk.
    private static func chunks(_ h: FileHandle, _ size: Int, bigEndian: Bool) -> TrackTags? {
        var p = 12, id3Tags: TrackTags?, info = TrackTags(), any = false
        while p + 8 <= size, let head = bytes(h, p, 8), head.count == 8 {
            let len = bigEndian ? be32(head[4..<8]) : TagWriter.Flac.le32(head, 4)
            let id = text(head[0..<4])
            if id.uppercased() == "ID3 " { id3Tags = id3(h, at: p + 8) }
            else if id == "LIST", len < 1 << 20, let b = bytes(h, p + 8, len), b.count == len, b.count > 4, text(b[0..<4]) == "INFO" {
                var q = 4
                while q + 8 <= b.count {
                    let n = TagWriter.Flac.le32(b, q + 4), key = text(b[q..<q + 4])
                    guard n >= 0, q + 8 + n <= b.count else { break }
                    let v = latin(b[(q + 8)..<(q + 8 + n)].prefix { $0 != 0 }).trimmingCharacters(in: .whitespaces)
                    q += 8 + n + (n & 1)
                    if v.isEmpty { continue }
                    any = true
                    switch key {
                    case "INAM": info.title = v; case "IART": info.artist = v; case "IPRD": info.album = v
                    case "IGNR": info.add(genres: Genres.split(v))
                    case "ITRK", "IPRT": let n = TrackTags.numbers(v); info.trackNumber = n.0; info.trackTotal = n.1
                    case "ICRD": info.dates.release = SongDates.normalize(v); info.year = SongDates.year(info.dates.release)
                    default: break
                    }
                }
            }
            p += 8 + len + (len & 1)
        }
        guard var t = id3Tags else { return any ? info : nil }
        t.fill(from: info)
        return t
    }

    // MARK: MP4

    enum MP4 {
        /// moov › udta › meta › ilst.
        static func read(_ h: FileHandle, _ size: Int) -> TrackTags? {
            guard let moov = find("moov", h, 0, size), let udta = find("udta", h, moov.0, moov.1), let meta = find("meta", h, udta.0, udta.1),
                  let ilst = find("ilst", h, meta.0 + 4, meta.1) ?? find("ilst", h, meta.0, meta.1) else { return nil }
            var t = TrackTags(), p = ilst.0
            while let a = atom(h, p, ilst.1) {
                p = a.end
                // pictures are read by AVFoundation
                guard a.id != "covr", a.end - a.start < 1 << 20, let b = bytes(h, a.start, a.end - a.start) else { continue }
                apply(a.id, b, &t)
            }
            return t == TrackTags() ? nil : t
        }

        private static func apply(_ id: String, _ b: [UInt8], _ t: inout TrackTags) {
            var values: [[UInt8]] = [], name: String?
            var p = 0
            while p + 8 <= b.count {
                let n = be32(b[p..<p + 4])
                guard n >= 8, p + n <= b.count else { break }
                let kind = text(b[(p + 4)..<(p + 8)])
                if kind == "data", n >= 16 { values.append(Array(b[(p + 16)..<(p + n)])) }
                if kind == "name", n >= 12 { name = text(b[(p + 12)..<(p + n)]) }
                p += n
            }
            guard let first = values.first else { return }
            let s = text(first).trimmingCharacters(in: .whitespacesAndNewlines)
            func pair() -> (Int?, Int?) {
                func n(_ i: Int) -> Int? { i + 1 < first.count ? (Int(first[i]) << 8 | Int(first[i + 1])).nonZero : nil }
                return (n(2), n(4))
            }
            switch id {
            case "\u{A9}nam": t.title = s.nonEmpty
            case "\u{A9}ART": t.artist = s.nonEmpty
            case "\u{A9}alb": t.album = s.nonEmpty
            case "aART": t.albumArtist = s.nonEmpty
            case "\u{A9}wrt": t.composer = s.nonEmpty
            case "\u{A9}gen": t.add(genres: values.flatMap { Genres.split(text($0)) })
            case "gnre": if t.genres.isEmpty, first.count >= 2 { let n = Int(first[0]) << 8 | Int(first[1]); if n > 0, Genres.id3.indices.contains(n - 1) { t.add(genres: [Genres.id3[n - 1]]) } }
            case "trkn": let n = pair(); t.trackNumber = n.0; t.trackTotal = n.1
            case "disk": let n = pair(); t.discNumber = n.0; t.discTotal = n.1
            case "\u{A9}day": if t.dates.release == nil { t.dates.release = SongDates.normalize(s) }; t.year = t.year ?? SongDates.year(s)
            case "----": if let name, !s.isEmpty { t.apply(named: name, s) }
            default: break
            }
        }

        private static func atom(_ h: FileHandle, _ p: Int, _ end: Int) -> (id: String, start: Int, end: Int)? {
            guard p + 8 <= end, let b = bytes(h, p, 16), b.count >= 8 else { return nil }
            var n = be32(b[0..<4]), start = p + 8
            // 1: a 64-bit size follows; 0: up to the end of the file
            if n == 1, b.count == 16 { n = b[8..<16].reduce(0) { ($0 & 0x7F_FFFF_FFFF_FFFF) << 8 | Int($1) }; start = p + 16 } else if n == 0 { n = end - p }
            guard n >= start - p, n <= end - p else { return nil }
            // "©" is one byte, 0xA9
            return (String(String.UnicodeScalarView(b[4..<8].map { Unicode.Scalar($0) })), start, p + n)
        }
        private static func find(_ id: String, _ h: FileHandle, _ from: Int, _ end: Int) -> (Int, Int)? {
            var p = from
            while let a = atom(h, p, end) { if a.id == id { return (a.start, a.end) }; p = a.end }
            return nil
        }
    }
}

private extension Int { var nonZero: Int? { self == 0 ? nil : self } }
private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
