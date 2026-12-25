import Foundation

// Port of core/metadata/TagWriter.kt: writes tag edits into a *copy* of a FLAC (Vorbis comments,
// picture) or MP3 (ID3v2.3/2.4) file. Unrelated tags, lyrics and artwork are kept and the audio data
// is copied byte for byte. The caller replaces the original only after the copy is complete and a
// backup exists, so an interrupted write never damages the file.

public enum TagField: String, Codable, CaseIterable, Sendable { case title, artist, album, albumArtist, genre, year, track, disc, composer }

public struct EmbeddedPicture: Equatable, Sendable { public let mimeType: String; public let data: Data; public init(mimeType: String, data: Data) { self.mimeType = mimeType; self.data = data } }

public enum TagWriter {
    public struct UnsupportedFormat: Error, LocalizedError { public let message: String; public var errorDescription: String? { message } }

    public static func canWrite(_ url: URL) -> Bool { (try? format(url)) != nil }

    static func format(_ url: URL) throws -> String? {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let head = [UInt8](h.readData(ofLength: 10))
        if head.count < 10 { return nil }
        if head[0...3] == [0x66, 0x4C, 0x61, 0x43] { return "flac" }
        if head[0...2] == [0x49, 0x44, 0x33] && (3...4).contains(head[3]) { return "mp3" }
        if head[0] == 0xFF && head[1] & 0xE0 == 0xE0 { return "mp3" }
        return nil
    }

    /// Writes `src` with `edits` applied (nil or blank removes the field) and, if given, `picture` as the front cover, to `out`.
    public static func write(_ src: URL, to out: URL, edits: [TagField: String?], picture: EmbeddedPicture? = nil) throws {
        let data = try Data(contentsOf: src, options: .mappedIfSafe)
        let bytes: Data
        switch try format(src) {
        case "flac": bytes = try Flac.write([UInt8](data), edits, picture)
        case "mp3": bytes = try Id3.write([UInt8](data), edits, picture)
        default: throw UnsupportedFormat(message: "Writing tags is supported for FLAC and MP3 files")
        }
        try bytes.write(to: out, options: .atomic)
    }

    /// Where the audio starts (after the FLAC metadata blocks or the ID3v2 tag), or nil if unknown.
    public static func audioOffset(_ url: URL) -> Int? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let head = [UInt8](h.readData(ofLength: 10))
        guard head.count == 10 else { return nil }
        if head[0...3] == [0x66, 0x4C, 0x61, 0x43] {
            var p = 4
            while true {
                try? h.seek(toOffset: UInt64(p))
                let hdr = [UInt8](h.readData(ofLength: 4))
                guard hdr.count == 4 else { return nil }
                p += 4 + (Int(hdr[1]) << 16 | Int(hdr[2]) << 8 | Int(hdr[3]))
                if hdr[0] & 0x80 != 0 { return p }
            }
        }
        if head[0...2] == [0x49, 0x44, 0x33] {
            let size = Id3.syncsafe(head, 6)
            return 10 + size + (head[3] == 4 && head[5] & 0x10 != 0 ? 10 : 0)
        }
        if head[0] == 0xFF && head[1] & 0xE0 == 0xE0 { return 0 }
        return nil
    }

    /// True when both files carry byte-identical audio (only the tags differ). Used to verify a tag
    /// edit before the original file is replaced.
    public static func sameAudio(_ a: URL, _ b: URL) -> Bool {
        guard let oa = audioOffset(a), let ob = audioOffset(b),
              let ha = try? FileHandle(forReadingFrom: a), let hb = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? ha.close(); try? hb.close() }
        let la = (try? ha.seekToEnd()) ?? 0, lb = (try? hb.seekToEnd()) ?? 0
        guard Int(la) - oa == Int(lb) - ob else { return false }
        try? ha.seek(toOffset: UInt64(oa)); try? hb.seek(toOffset: UInt64(ob))
        while true {
            let x = ha.readData(ofLength: 1 << 20), y = hb.readData(ofLength: 1 << 20)
            if x != y { return false }
            if x.isEmpty { return true }
        }
    }

    /// Ordered like the Kotlin map iteration of TagField (declaration order), so output bytes match.
    static func ordered(_ edits: [TagField: String?]) -> [(TagField, String?)] {
        TagField.allCases.compactMap { f in edits.keys.contains(f) ? (f, edits[f]!) : nil }
    }

    enum Flac {
        static let keys: [TagField: [String]] = [
            .title: ["TITLE"], .artist: ["ARTIST"], .album: ["ALBUM"], .albumArtist: ["ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"],
            .genre: ["GENRE"], .year: ["DATE", "YEAR"], .track: ["TRACKNUMBER"], .disc: ["DISCNUMBER"], .composer: ["COMPOSER"],
        ]
        struct Block { let type: Int; let data: [UInt8] }

        static func write(_ b: [UInt8], _ edits: [TagField: String?], _ picture: EmbeddedPicture?) throws -> Data {
            var blocks: [Block] = []
            var p = 4
            while true {
                guard p + 4 <= b.count else { throw UnsupportedFormat(message: "Truncated FLAC metadata") }
                let last = b[p] & 0x80 != 0
                let type = Int(b[p] & 0x7F)
                let len = Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
                p += 4
                guard p + len <= b.count else { throw UnsupportedFormat(message: "Truncated FLAC metadata") }
                blocks.append(Block(type: type, data: Array(b[p..<p + len])))
                p += len
                if last { break }
            }
            let audioStart = p
            guard blocks.first?.type == 0 else { throw UnsupportedFormat(message: "FLAC without STREAMINFO") }
            let (vendor, comments) = blocks.first { $0.type == 4 }.map { parseComments($0.data) } ?? ("Seemless", [])
            let dropped = Set(edits.keys.flatMap { keys[$0]! })
            let kept = comments.filter { !dropped.contains(String($0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").uppercased()) }
            let added = ordered(edits).compactMap { f, v -> String? in
                guard let t = v?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                return keys[f]![0] + "=" + t
            }
            let newComment = Block(type: 4, data: encodeComments(vendor, kept + added))
            let others = blocks.filter { $0.type != 4 && $0.type != 1 && !(picture != nil && $0.type == 6) }
            var result = [others[0], newComment] + others.dropFirst()
            if let pic = picture { result.append(Block(type: 6, data: encodePicture(pic))) }
            let oldSpace = audioStart - 4
            let needed = result.reduce(0) { $0 + 4 + $1.data.count }
            let padding = needed + 4 <= oldSpace ? oldSpace - needed - 4 : 4096
            result.append(Block(type: 1, data: [UInt8](repeating: 0, count: padding)))
            var o = Data([0x66, 0x4C, 0x61, 0x43])
            for (i, blk) in result.enumerated() {
                guard blk.data.count < 1 << 24 else { throw UnsupportedFormat(message: "metadata block too large") }
                o.append(UInt8((i == result.count - 1 ? 0x80 : 0) | blk.type))
                o.append(UInt8(blk.data.count >> 16 & 0xFF)); o.append(UInt8(blk.data.count >> 8 & 0xFF)); o.append(UInt8(blk.data.count & 0xFF))
                o.append(contentsOf: blk.data)
            }
            o.append(contentsOf: b[audioStart...])
            return o
        }

        static func le32(_ b: [UInt8], _ p: Int) -> Int { Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16 | Int(b[p + 3]) << 24 }

        static func parseComments(_ b: [UInt8]) -> (String, [String]) {
            var p = 0
            let vl = le32(b, p); p += 4
            let vendor = String(decoding: b[p..<p + vl], as: UTF8.self); p += vl
            let n = le32(b, p); p += 4
            var list: [String] = []
            for _ in 0..<n { let l = le32(b, p); p += 4; list.append(String(decoding: b[p..<p + l], as: UTF8.self)); p += l }
            return (vendor, list)
        }

        static func encodeComments(_ vendor: String, _ list: [String]) -> [UInt8] {
            var o: [UInt8] = []
            func le(_ v: Int) { o += [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
            let vb = Array(vendor.utf8); le(vb.count); o += vb
            le(list.count)
            for c in list { let cb = Array(c.utf8); le(cb.count); o += cb }
            return o
        }

        static func encodePicture(_ p: EmbeddedPicture) -> [UInt8] {
            var o: [UInt8] = []
            func be(_ v: Int) { o += [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
            be(3)
            let mime = Array(p.mimeType.utf8); be(mime.count); o += mime
            be(0); be(0); be(0); be(0); be(0)
            be(p.data.count); o += [UInt8](p.data)
            return o
        }
    }

    enum Id3 {
        static func frameId(_ f: TagField, _ v: Int) -> String {
            switch f {
            case .title: return "TIT2"; case .artist: return "TPE1"; case .album: return "TALB"; case .albumArtist: return "TPE2"
            case .genre: return "TCON"; case .year: return v == 4 ? "TDRC" : "TYER"; case .track: return "TRCK"; case .disc: return "TPOS"
            case .composer: return "TCOM"
            }
        }
        struct Frame { let id: String; let flags: Int; let body: [UInt8] }
        static func syncsafe(_ b: [UInt8], _ p: Int) -> Int { Int(b[p] & 0x7F) << 21 | Int(b[p + 1] & 0x7F) << 14 | Int(b[p + 2] & 0x7F) << 7 | Int(b[p + 3] & 0x7F) }
        static func be32(_ b: [UInt8], _ p: Int) -> Int { Int(b[p]) << 24 | Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3]) }

        static func write(_ b: [UInt8], _ edits: [TagField: String?], _ picture: EmbeddedPicture?) throws -> Data {
            var version = 4
            var frames: [Frame] = []
            var audioStart = 0
            if b.count >= 10 && b[0...2] == [0x49, 0x44, 0x33] {
                version = Int(b[3])
                let flags = Int(b[5])
                guard (3...4).contains(version) else { throw UnsupportedFormat(message: "ID3v2.\(version) tags cannot be written") }
                if flags & 0x80 != 0 || flags & 0x40 != 0 { throw UnsupportedFormat(message: "ID3 tags with unsynchronisation or an extended header cannot be written") }
                let size = syncsafe(b, 6)
                guard 10 + size <= b.count else { throw UnsupportedFormat(message: "Truncated ID3 tag") }
                let body = Array(b[10..<10 + size])
                audioStart = 10 + size + (version == 4 && flags & 0x10 != 0 ? 10 : 0)
                var p = 0
                while p + 10 <= size {
                    if body[p] == 0 { break }
                    let id = String(decoding: body[p..<p + 4], as: UTF8.self)
                    let len = version == 4 ? syncsafe(body, p + 4) : be32(body, p + 4)
                    let fl = Int(body[p + 8]) << 8 | Int(body[p + 9])
                    if len <= 0 || p + 10 + len > size { break }
                    frames.append(Frame(id: id, flags: fl, body: Array(body[(p + 10)..<(p + 10 + len)])))
                    p += 10 + len
                }
            }
            let editedIds = Set(edits.keys.flatMap { [frameId($0, 3), frameId($0, 4)] })
            frames = frames.filter { !editedIds.contains($0.id) && !(picture != nil && $0.id == "APIC") }
            for (f, v) in ordered(edits) {
                guard let text = v?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                let body: [UInt8] = version == 4 ? [3] + Array(text.utf8)
                    : [1, 0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
                frames.append(Frame(id: frameId(f, version), flags: 0, body: body))
            }
            if let pic = picture {
                frames.append(Frame(id: "APIC", flags: 0, body: [0] + Array(pic.mimeType.utf8) + [0, 3, 0] + [UInt8](pic.data)))
            }
            var tag: [UInt8] = []
            for fr in frames {
                tag += Array(fr.id.utf8)
                let n = fr.body.count
                tag += version == 4 ? [UInt8(n >> 21 & 0x7F), UInt8(n >> 14 & 0x7F), UInt8(n >> 7 & 0x7F), UInt8(n & 0x7F)]
                                    : [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
                tag += [UInt8(fr.flags >> 8 & 0xFF), UInt8(fr.flags & 0xFF)]
                tag += fr.body
            }
            let padding = 1024
            let size = tag.count + padding
            guard size < 1 << 28 else { throw UnsupportedFormat(message: "tag too large") }
            var o = Data([0x49, 0x44, 0x33, UInt8(version), 0, 0, UInt8(size >> 21 & 0x7F), UInt8(size >> 14 & 0x7F), UInt8(size >> 7 & 0x7F), UInt8(size & 0x7F)])
            o.append(contentsOf: tag)
            o.append(contentsOf: [UInt8](repeating: 0, count: padding))
            o.append(contentsOf: b[min(audioStart, b.count)...])
            return o
        }
    }
}
