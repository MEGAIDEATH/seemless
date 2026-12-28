import Foundation

// Reading what an M4A file really contains, and writing its tags. Written from the published structure
// of the format (ISO/IEC 14496-12 and -14, and the iTunes metadata atoms).

public enum MP4Error: Error, Equatable, LocalizedError {
    case notMP4, damaged, fragmented, tooLarge
    public var errorDescription: String? {
        switch self {
        case .notMP4: return "The file is not an M4A file."
        case .damaged: return "The M4A file is damaged."
        case .fragmented: return "The M4A file is in pieces, so its tags cannot be written."
        case .tooLarge: return "The M4A file is too large for its tags to be written."
        }
    }
}

/// The audio of an M4A file as its own tables describe it, whatever its name or its server say.
public struct MP4AudioInfo: Equatable, Sendable {
    public enum Codec: Equatable, Sendable {
        case aacLC
        /// AAC of another kind (HE-AAC and so on).
        case aac(objectType: Int)
        case alac
        /// Encrypted by a store or streaming service.
        case protected
        case other(String)
    }
    public var codec: Codec
    public var sampleRate: Int
    public var channels: Int
    public var durationMs: Int64
    /// Average over the whole file, bits per second.
    public var bitrate: Int
    public var isAAC: Bool { switch codec { case .aacLC, .aac: return true; default: return false } }

    /// Nil when the file has no audio track.
    public static func read(_ url: URL) throws -> MP4AudioInfo? {
        let h: FileHandle
        do { h = try FileHandle(forReadingFrom: url) } catch { throw MP4Error.notMP4 }
        defer { try? h.close() }
        let top = try MP4Boxes.topLevel(h)
        guard top.first?.id == "ftyp" else { throw MP4Error.notMP4 }
        guard let m = top.first(where: { $0.id == "moov" }) else { throw MP4Error.damaged }
        let moov = try MP4Boxes.load(h, m)
        for trak in MP4Boxes.children(moov, 8..<moov.count) where trak.id == "trak" {
            if let i = audio(moov, trak.body) { return i }
        }
        return nil
    }

    private static func audio(_ b: [UInt8], _ trak: Range<Int>) -> MP4AudioInfo? {
        func find(_ id: String, _ r: Range<Int>) -> Range<Int>? { MP4Boxes.children(b, r).first { $0.id == id }?.body }
        guard let mdia = find("mdia", trak), let hdlr = find("hdlr", mdia), hdlr.count >= 12, Array(b[hdlr.lowerBound + 8..<hdlr.lowerBound + 12]) == Array("soun".utf8),
              let mdhd = find("mdhd", mdia), mdhd.count >= 24, let minf = find("minf", mdia), let stbl = find("stbl", minf), let stsd = find("stsd", stbl), stsd.count > 8,
              let entry = MP4Boxes.children(b, stsd.lowerBound + 8..<stsd.upperBound).first, entry.body.count >= 28 else { return nil }
        let wide = b[mdhd.lowerBound] == 1, at = mdhd.lowerBound + (wide ? 20 : 12)
        guard at + (wide ? 12 : 8) <= mdhd.upperBound else { return nil }
        let scale = MP4Boxes.be(b, at, 4), length = MP4Boxes.be(b, at + 4, wide ? 8 : 4)
        let ms = scale > 0 && length > 0 ? Int64(Double(length) * 1000 / Double(scale)) : 0
        var bytes = 0
        if let z = find("stsz", stbl), z.count >= 12 {
            let one = MP4Boxes.be(b, z.lowerBound + 4, 4), n = MP4Boxes.be(b, z.lowerBound + 8, 4)
            if one > 0 { bytes = one * n } else if n <= (z.count - 12) / 4 { for i in 0..<n { bytes += MP4Boxes.be(b, z.lowerBound + 12 + i * 4, 4) } }
        }
        let e = entry.body.lowerBound
        var channels = MP4Boxes.be(b, e + 16, 2), rate = MP4Boxes.be(b, e + 24, 2)
        // QuickTime's versions 1 and 2 of the entry are longer
        let version = MP4Boxes.be(b, e + 8, 2), inner = e + 28 + (version == 1 ? 16 : version == 2 ? 36 : 0)
        let codec: Codec
        switch entry.id {
        case "enca", "drms": codec = .protected
        case "alac": codec = .alac
        case "mp4a":
            var esds = inner <= entry.body.upperBound ? find("esds", inner..<entry.body.upperBound) : nil
            if esds == nil, inner <= entry.body.upperBound, let wave = find("wave", inner..<entry.body.upperBound) { esds = find("esds", wave) }
            guard let esds, let d = decoder(Array(b[esds].dropFirst(4))) else { codec = .other("MP4 audio"); break }
            if [0x40, 0x67].contains(d.type) {
                codec = d.object == 2 || d.type == 0x67 ? .aacLC : .aac(objectType: d.object)
                if let c = d.channels, c > 0 { channels = c }
                if let r = d.rate { rate = r }
            } else { codec = .other([0x69, 0x6B].contains(d.type) ? "MP3" : "MP4 audio") }
        default: codec = .other(entry.id)
        }
        return MP4AudioInfo(codec: codec, sampleRate: rate, channels: channels, durationMs: ms, bitrate: ms > 0 ? Int(Int64(bytes) * 8000 / ms) : 0)
    }

    private static let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
    /// The object type and the AudioSpecificConfig inside an `esds` descriptor.
    private static func decoder(_ b: [UInt8]) -> (type: Int, object: Int, rate: Int?, channels: Int?)? {
        var p = 0, type: Int?
        func length() -> Int? {
            var n = 0
            for _ in 0..<4 { guard p < b.count else { return nil }; let x = b[p]; p += 1; n = n << 7 | Int(x & 0x7F); if x & 0x80 == 0 { return n } }
            return n
        }
        while p < b.count {
            let tag = b[p]; p += 1
            guard let n = length() else { break }
            switch tag {
            case 3:
                guard p + 3 <= b.count else { return nil }
                let f = b[p + 2]; p += 3
                if f & 0x80 != 0 { p += 2 }
                if f & 0x40 != 0 { guard p < b.count else { return nil }; p += 1 + Int(b[p]) }
                if f & 0x20 != 0 { p += 2 }
            case 4:
                guard p + 13 <= b.count else { return nil }
                type = Int(b[p]); p += 13
            case 5:
                guard let type, n >= 2, p + 2 <= b.count else { return type.map { ($0, 0, nil, nil) } }
                var object = Int(b[p] >> 3)
                // LC with a marked extension behind it (0x2B7, type 5, present) is HE-AAC
                if object == 2, n >= 5, p + 5 <= b.count, b[p + 2] == 0x56, b[p + 3] == 0xE5, b[p + 4] & 0x80 != 0 { object = 5 }
                let r = Int(b[p] & 7) << 1 | Int(b[p + 1] >> 7), c = Int(b[p + 1] >> 3 & 15)
                return (type, object, rates.indices.contains(r) ? rates[r] : nil, c == 7 ? 8 : c)
            default: p += n
            }
        }
        return type.map { ($0, 0, nil, nil) }
    }
}

enum MP4Boxes {
    struct Box { let id: String; let start: Int; let header: Int; let size: Int }
    static let largestIndex = 64 << 20

    static func be(_ b: [UInt8], _ at: Int, _ n: Int) -> Int { b[at..<at + n].reduce(0) { ($0 & 0x7F_FFFF_FFFF_FFFF) << 8 | Int($1) } }
    /// "©" is one byte, 0xA9.
    static func name(_ b: ArraySlice<UInt8>) -> String { String(String.UnicodeScalarView(b.map { Unicode.Scalar($0) })) }

    static func topLevel(_ h: FileHandle) throws -> [Box] {
        let end = Int(try h.seekToEnd())
        var out: [Box] = [], p = 0
        while p + 8 <= end {
            guard let b = FileTags.bytes(h, p, 16), b.count >= 8 else { throw MP4Error.damaged }
            var n = be(b, 0, 4), head = 8
            if n == 1 { guard b.count == 16 else { throw MP4Error.damaged }; n = be(b, 8, 8); head = 16 } else if n == 0 { n = end - p }
            guard n >= head, n <= end - p else { if out.isEmpty { throw MP4Error.notMP4 }; throw MP4Error.damaged }
            out.append(Box(id: name(b[4..<8]), start: p, header: head, size: n))
            p += n
        }
        return out
    }
    /// A whole box with its header (always 8 bytes in the result).
    static func load(_ h: FileHandle, _ x: Box) throws -> [UInt8] {
        guard x.size <= largestIndex else { throw MP4Error.tooLarge }
        guard let b = FileTags.bytes(h, x.start + x.header, x.size - x.header), b.count == x.size - x.header else { throw MP4Error.damaged }
        return box(x.id, b)
    }
    /// The boxes inside a range; reading ends at the first one that does not fit.
    static func children(_ b: [UInt8], _ r: Range<Int>) -> [(id: String, whole: Range<Int>, body: Range<Int>)] {
        var out: [(id: String, whole: Range<Int>, body: Range<Int>)] = [], p = r.lowerBound
        while p + 8 <= r.upperBound {
            var n = be(b, p, 4), head = 8
            if n == 1, p + 16 <= r.upperBound { n = be(b, p + 8, 8); head = 16 } else if n == 0 { n = r.upperBound - p }
            guard n >= head, n <= r.upperBound - p else { break }
            out.append((name(b[p + 4..<p + 8]), p..<p + n, p + head..<p + n))
            p += n
        }
        return out
    }
    static func number(_ n: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: n >> (8 * (bytes - 1 - $0))) } }
    static func box(_ id: String, _ body: [UInt8]) -> [UInt8] { number(body.count + 8, 4) + id.unicodeScalars.map { UInt8($0.value) } + body }
}

/// Tags as the iTunes atoms of an M4A file.
public struct MP4Tags: Sendable {
    /// Atom (or "----:NAME") and its bytes, in the order they are written.
    private(set) var items: [(key: String, bytes: [UInt8])] = []
    public init() {}
    public var isEmpty: Bool { items.isEmpty }

    private static func data(_ type: Int, _ v: [UInt8]) -> [UInt8] { MP4Boxes.box("data", MP4Boxes.number(type, 4) + [0, 0, 0, 0] + v) }
    private mutating func put(_ key: String, _ bytes: [UInt8]) { items.removeAll { $0.key == key }; items.append((key, bytes)) }

    public mutating func text(_ atom: String, _ v: String?) {
        guard let v, !v.isEmpty else { return }
        put(atom, MP4Boxes.box(atom, Self.data(1, Array(v.utf8))))
    }
    public mutating func pair(_ atom: String, _ n: Int?, _ total: Int?) {
        guard let n, (1...0xFFFF).contains(n) else { return }
        let t = total.flatMap { (1...0xFFFF).contains($0) ? $0 : nil } ?? 0
        put(atom, MP4Boxes.box(atom, Self.data(0, [0, 0] + MP4Boxes.number(n, 2) + MP4Boxes.number(t, 2) + (atom == "trkn" ? [0, 0] : []))))
    }
    public mutating func integer(_ atom: String, _ n: Int?, bytes: Int) {
        guard let n, n >= 0, bytes == 8 || n < 1 << (8 * bytes) else { return }
        put(atom, MP4Boxes.box(atom, Self.data(21, MP4Boxes.number(n, bytes))))
    }
    /// A field without an atom of its own, under the name taggers use for it.
    public mutating func named(_ name: String, _ values: [String]) {
        let v = values.filter { !$0.isEmpty }
        guard !v.isEmpty else { return }
        let head = MP4Boxes.box("mean", [0, 0, 0, 0] + Array("com.apple.iTunes".utf8)) + MP4Boxes.box("name", [0, 0, 0, 0] + Array(name.utf8))
        put("----:" + name.uppercased(), MP4Boxes.box("----", head + v.flatMap { Self.data(1, Array($0.utf8)) }))
    }
    public mutating func named(_ name: String, _ value: String?) { named(name, [value].compactMap { $0 }) }
    /// JPEG or PNG; anything else is not a cover an M4A file can hold.
    public mutating func cover(_ d: Data?) {
        guard let d, d.count > 8 else { return }
        let type: Int
        if d.starts(with: [0xFF, 0xD8, 0xFF]) { type = 13 } else if d.starts(with: [0x89, 0x50, 0x4E, 0x47]) { type = 14 } else { return }
        put("covr", MP4Boxes.box("covr", Self.data(type, [UInt8](d))))
    }
}

extension MP4Tags {
    /// Everything known about a song. The date of this edition and the original release stay apart.
    public init(_ t: Track, artwork: Data? = nil) {
        self.init()
        let c = t.catalogue, k = c?.credits
        text("\u{A9}nam", t.title); text("\u{A9}ART", t.artist); text("\u{A9}alb", t.album); text("aART", t.albumArtist)
        text("\u{A9}wrt", t.composer); text("\u{A9}gen", t.allGenres.first)
        text("\u{A9}day", t.dates.release ?? t.year.map(String.init))
        pair("trkn", t.trackNumber, t.trackTotal); pair("disk", t.discNumber, t.discTotal)
        text("cprt", c?.copyright)
        if let e = c?.explicit { integer("rtng", e ? 1 : 0, bytes: 1) }
        integer("stik", 1, bytes: 1)   // music
        if c?.collectionType?.lowercased() == "compilation" || t.albumArtist.map(PrimaryArtist.isCompilation) == true { integer("cpil", 1, bytes: 1) }
        integer("cnID", c?.trackId, bytes: 4); integer("plID", c?.albumId, bytes: 8); integer("atID", c?.artistId, bytes: 4)
        named("ORIGINALDATE", t.dates.original); named("REISSUEDATE", t.dates.reissue)
        named("GENRE", t.allGenres.count > 1 ? t.allGenres : [])
        named("ISRC", k?.isrc ?? t.download?.isrc)
        if let k {
            named("ARTISTS", k.artists); named("BARCODE", k.upc); named("LABEL", k.label); named("CATALOGNUMBER", k.catalogNumber)
            named("SONGWRITER", k.songwriters); named("PRODUCER", k.producers); named("RELEASETYPE", k.albumType)
            for (role, l) in Dictionary(grouping: k.others, by: \.role).sorted(by: { $0.key < $1.key }) { named(role.uppercased(), l.map(\.name)) }
            named("MusicBrainz Track Id", k.recordingId); named("MusicBrainz Album Id", k.releaseId); named("MusicBrainz Artist Id", k.artistIds)
        }
        if let d = t.download { named("SOURCE", d.source); named("LICENSE", d.licenseURL ?? d.license); named("WEBSITE", d.pageURL) }
        cover(artwork)
    }
}

public enum MP4TagWriter {
    /// Writes `source` with these tags to a new file. The audio is copied bit for bit, and tags that are not
    /// replaced (among them the exact length for gapless playback) are kept.
    public static func write(_ tags: MP4Tags, from source: URL, to target: URL) throws {
        let h: FileHandle
        do { h = try FileHandle(forReadingFrom: source) } catch { throw MP4Error.notMP4 }
        defer { try? h.close() }
        let top = try MP4Boxes.topLevel(h)
        guard top.first?.id == "ftyp" else { throw MP4Error.notMP4 }
        guard !top.contains(where: { $0.id == "moof" }) else { throw MP4Error.fragmented }
        let indexes = top.filter { $0.id == "moov" }
        guard indexes.count == 1, let m = indexes.first else { throw MP4Error.damaged }
        let moov = try MP4Boxes.load(h, m)
        let parts = MP4Boxes.children(moov, 8..<moov.count)
        guard parts.last?.whole.upperBound == moov.count, parts.contains(where: { $0.id == "trak" }) else { throw MP4Error.damaged }
        guard !parts.contains(where: { $0.id == "mvex" }) else { throw MP4Error.fragmented }

        var body: [UInt8] = [], written = false
        for p in parts {
            if p.id == "udta", !written { body += udta(moov, p.body, tags); written = true } else { body += moov[p.whole] }
        }
        if !written { body += udta([], 0..<0, tags) }
        guard body.count < MP4Boxes.largestIndex * 2 else { throw MP4Error.tooLarge }
        var new = MP4Boxes.box("moov", body)
        // audio behind the index moves by as much as the index grew
        let delta = new.count - m.size
        if delta != 0 { try move(&new, 8..<new.count, by: delta, from: m.start + m.size) }

        guard FileManager.default.createFile(atPath: target.path, contents: nil), let o = try? FileHandle(forWritingTo: target) else { throw CocoaError(.fileWriteUnknown) }
        var done = false
        defer { try? o.close(); if !done { try? FileManager.default.removeItem(at: target) } }
        for x in top {
            if x.id == "moov" { try o.write(contentsOf: Data(new)); continue }
            try h.seek(toOffset: UInt64(x.start))
            var left = x.size
            while left > 0 {
                guard let d = try h.read(upToCount: min(left, 1 << 20)), !d.isEmpty else { throw MP4Error.damaged }
                try o.write(contentsOf: d); left -= d.count
            }
        }
        try o.synchronize()
        done = true
    }

    private static func udta(_ b: [UInt8], _ r: Range<Int>, _ tags: MP4Tags) -> [UInt8] {
        var body: [UInt8] = [], done = false
        for c in MP4Boxes.children(b, r) {
            if c.id == "meta", !done, let m = meta(b, c.body, tags) { body += m; done = true } else { body += b[c.whole] }
        }
        if !done {
            let hdlr = MP4Boxes.box("hdlr", [UInt8](repeating: 0, count: 8) + Array("mdirappl".utf8) + [UInt8](repeating: 0, count: 9))
            body += MP4Boxes.box("meta", [0, 0, 0, 0] + hdlr + ilst(b, 0..<0, tags))
        }
        return MP4Boxes.box("udta", body)
    }
    /// Nil for a `meta` box that is not iTunes' (it is kept as it is).
    private static func meta(_ b: [UInt8], _ r: Range<Int>, _ tags: MP4Tags) -> [UInt8]? {
        // version and flags come first, except in files made by QuickTime
        let full = r.count >= 4 && MP4Boxes.be(b, r.lowerBound, 4) == 0
        let parts = MP4Boxes.children(b, r.lowerBound + (full ? 4 : 0)..<r.upperBound)
        guard let h = parts.first(where: { $0.id == "hdlr" }), h.body.count >= 12, MP4Boxes.name(b[h.body.lowerBound + 8..<h.body.lowerBound + 12]) == "mdir" else { return nil }
        var body: [UInt8] = full ? [0, 0, 0, 0] : [], done = false
        for c in parts {
            if c.id == "ilst", !done { body += ilst(b, c.body, tags); done = true }
            else if c.id != "free" { body += b[c.whole] }
        }
        if !done { body += ilst(b, 0..<0, tags) }
        return MP4Boxes.box("meta", body)
    }
    private static func ilst(_ b: [UInt8], _ r: Range<Int>, _ tags: MP4Tags) -> [UInt8] {
        var replaced = Set(tags.items.map(\.key)), body: [UInt8] = []
        if replaced.contains("\u{A9}gen") { replaced.insert("gnre") }
        for t in tags.items { body += t.bytes }
        for c in MP4Boxes.children(b, r) {
            var key = c.id
            if c.id == "----", let n = MP4Boxes.children(b, c.body).first(where: { $0.id == "name" }), n.body.count > 4 {
                key = "----:" + FileTags.text(b[n.body.lowerBound + 4..<n.body.upperBound]).uppercased()
            }
            if !replaced.contains(key) { body += b[c.whole] }
        }
        return MP4Boxes.box("ilst", body)
    }

    /// Corrects the tables that say where the audio is (`stco`, `co64`) for everything at or behind `from`.
    private static func move(_ b: inout [UInt8], _ r: Range<Int>, by delta: Int, from: Int) throws {
        for c in MP4Boxes.children(b, r) {
            switch c.id {
            case "trak", "mdia", "minf", "stbl": try move(&b, c.body, by: delta, from: from)
            case "stco", "co64":
                let w = c.id == "stco" ? 4 : 8, at = c.body.lowerBound
                guard c.body.count >= 8 else { throw MP4Error.damaged }
                let n = MP4Boxes.be(b, at + 4, 4)
                guard n <= (c.body.count - 8) / w else { throw MP4Error.damaged }
                for i in 0..<n {
                    let p = at + 8 + i * w, old = MP4Boxes.be(b, p, w)
                    guard old >= from else { continue }
                    let new = old + delta
                    guard w == 8 || new <= 0xFFFF_FFFF else { throw MP4Error.tooLarge }
                    b.replaceSubrange(p..<p + w, with: MP4Boxes.number(new, w))
                }
            default: break
            }
        }
    }
}
