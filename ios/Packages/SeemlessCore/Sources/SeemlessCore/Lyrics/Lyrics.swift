import Foundation

// Port of core/lyrics/Lyrics.kt: LRC parser, SYLT decoder, RTL detection and source priority.
// Lyrics follow the *source* position (PositionMap), so they stay in sync through loop jumps.

public enum LyricsSourceType: String, Codable, CaseIterable, Sendable {
    case externalLrc, embeddedSynced, embeddedPlain, externalTxt, online
    public var label: String {
        switch self {
        case .externalLrc: return "Synced lyrics file (.lrc)"
        case .embeddedSynced: return "Embedded synced lyrics"
        case .embeddedPlain: return "Embedded lyrics"
        case .externalTxt: return "Lyrics text file (.txt)"
        case .online: return "Downloaded lyrics (LRCLIB)"
        }
    }
}

public struct LyricLine: Equatable, Codable, Sendable {
    /// Start in ms, or nil for unsynchronised text.
    public let timeMs: Int64?
    public let text: String
    public init(timeMs: Int64?, text: String) { self.timeMs = timeMs; self.text = text }
}

public struct LyricsDocument: Equatable, Sendable {
    public let lines: [LyricLine]
    public let synced: Bool
    public let source: LyricsSourceType
    public let metadata: [String: String]

    public init(lines: [LyricLine], synced: Bool, source: LyricsSourceType, metadata: [String: String] = [:]) {
        self.lines = lines; self.synced = synced; self.source = source; self.metadata = metadata
    }

    public var isRtl: Bool { Bidi.isPredominantlyRtl(lines.map(\.text).joined(separator: "\n")) }

    /// Index of the line active at `positionMs`, or -1 before the first line.
    public func indexAt(_ positionMs: Int64) -> Int {
        guard synced, !lines.isEmpty else { return -1 }
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if (lines[mid].timeMs ?? 0) <= positionMs { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }
}

public enum LrcParser {
    private static let timeTag = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2})(?::(\d{1,2}))?(?:[.:](\d{1,3}))?\]"#)
    private static let metaTag = try! NSRegularExpression(pattern: #"^\[([a-zA-Z#]+):(.*)\]\s*$"#)
    private static let wordTag = try! NSRegularExpression(pattern: #"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#)

    public static func looksLikeLrc(_ text: String) -> Bool {
        timeTag.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func lines(_ s: String) -> [String] {
        s.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).replacingOccurrences(of: "\r", with: "") }
    }

    public static func parse(_ text: String, source: LyricsSourceType = .externalLrc) -> LyricsDocument {
        let clean = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var meta: [String: String] = [:]
        var timed: [LyricLine] = []
        var offset: Int64 = 0
        for line in lines(clean) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            var tags: [Int64] = []
            var rest = trimmed
            while let m = timeTag.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), m.range.location == 0 {
                tags.append(toMillis(m, in: rest))
                rest = String(rest[Range(m.range, in: rest)!.upperBound...])
            }
            if tags.isEmpty {
                let ns = trimmed as NSString
                if let mm = metaTag.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                    let key = ns.substring(with: mm.range(at: 1)).lowercased()
                    let value = ns.substring(with: mm.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    meta[key] = value
                    if key == "offset" { offset = Int64(value) ?? 0 }
                }
                continue
            }
            let content = wordTag.stringByReplacingMatches(in: rest, range: NSRange(rest.startIndex..., in: rest), withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            for t in tags { timed.append(LyricLine(timeMs: t, text: content)) }
        }
        if timed.isEmpty { return parsePlain(clean, source: source == .externalLrc ? .externalTxt : source) }
        // a positive [offset:] shifts lyrics earlier
        let adjusted = timed.map { LyricLine(timeMs: max(0, $0.timeMs! - offset), text: $0.text) }.stableSorted { $0.timeMs! < $1.timeMs! }
        return LyricsDocument(lines: adjusted, synced: true, source: source, metadata: meta)
    }

    private static func toMillis(_ m: NSTextCheckingResult, in s: String) -> Int64 {
        let ns = s as NSString
        func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
        let a = Int64(g(1))!, b = Int64(g(2))!
        let hasHours = !g(3).isEmpty
        let (h, mi, sec) = hasHours ? (a, b, Int64(g(3))!) : (0, a, b)
        let frac = g(4)
        let ms: Int64
        switch frac.count {
        case 0: ms = 0
        case 1: ms = Int64(frac)! * 100
        case 2: ms = Int64(frac)! * 10
        default: ms = Int64(frac.prefix(3))!
        }
        return ((h * 60 + mi) * 60 + sec) * 1000 + ms
    }

    public static func parsePlain(_ text: String, source: LyricsSourceType) -> LyricsDocument {
        let clean = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var out: [LyricLine] = []
        var blank = 0
        for l in lines(clean) {
            if l.trimmingCharacters(in: .whitespaces).isEmpty { blank += 1; continue }
            if blank > 0 && !out.isEmpty { out.append(LyricLine(timeMs: nil, text: "")) }
            blank = 0
            out.append(LyricLine(timeMs: nil, text: l.trimmingCharacters(in: .whitespaces)))
        }
        return LyricsDocument(lines: out, synced: false, source: source)
    }

    /// Lyrics text of any kind: LRC when it has time tags, plain text otherwise.
    public static func document(_ text: String, synced: LyricsSourceType, plain: LyricsSourceType) -> LyricsDocument {
        looksLikeLrc(text) ? parse(text, source: synced) : parsePlain(text, source: plain)
    }

    /// Writes a document back as LRC (for export and for keeping edits).
    public static func format(_ doc: LyricsDocument) -> String {
        guard doc.synced else { return doc.lines.map(\.text).joined(separator: "\n") }
        return doc.lines.map { l in
            let t = l.timeMs ?? 0
            return String(format: "[%02lld:%02lld.%02lld]", t / 60_000, (t / 1000) % 60, (t % 1000) / 10) + l.text
        }.joined(separator: "\n")
    }
}

/// ID3v2 SYLT frame bodies with millisecond timestamps.
public enum SyltDecoder {
    public static func decode(_ body: [UInt8]) -> LyricsDocument? {
        guard body.count >= 7 else { return nil }
        let enc = Int(body[0])
        guard body[4] == 2 else { return nil } // 2 = milliseconds
        guard body[5] == 1 || body[5] == 0 else { return nil }
        var p = skipString(body, 6, enc)
        var lines: [LyricLine] = []
        while p < body.count {
            let end = findTerminator(body, p, enc)
            if end < 0 { break }
            var text = decodeString(Array(body[p..<end]), enc)
            p = end + terminatorLen(enc)
            if p + 4 > body.count { break }
            let t = Int64(body[p]) << 24 | Int64(body[p + 1]) << 16 | Int64(body[p + 2]) << 8 | Int64(body[p + 3])
            p += 4
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            lines.append(LyricLine(timeMs: t, text: text.trimmingCharacters(in: CharacterSet(charactersIn: "\n\r"))))
        }
        if lines.isEmpty { return nil }
        return LyricsDocument(lines: lines.stableSorted { $0.timeMs! < $1.timeMs! }, synced: true, source: .embeddedSynced)
    }

    static func terminatorLen(_ enc: Int) -> Int { enc == 1 || enc == 2 ? 2 : 1 }

    static func findTerminator(_ b: [UInt8], _ from: Int, _ enc: Int) -> Int {
        if terminatorLen(enc) == 1 {
            var i = from
            while i < b.count { if b[i] == 0 { return i }; i += 1 }
        } else {
            var i = from
            while i + 1 < b.count { if b[i] == 0 && b[i + 1] == 0 { return i }; i += 2 }
        }
        return -1
    }

    static func skipString(_ b: [UInt8], _ from: Int, _ enc: Int) -> Int {
        let end = findTerminator(b, from, enc)
        return end < 0 ? b.count : end + terminatorLen(enc)
    }

    static func decodeString(_ b: [UInt8], _ enc: Int) -> String {
        switch enc {
        case 0: return String(b.map { Character(Unicode.Scalar($0)) })
        case 1:
            if b.count >= 2 && b[0] == 0xFF && b[1] == 0xFE { return String(data: Data(b.dropFirst(2)), encoding: .utf16LittleEndian) ?? "" }
            if b.count >= 2 && b[0] == 0xFE && b[1] == 0xFF { return String(data: Data(b.dropFirst(2)), encoding: .utf16BigEndian) ?? "" }
            return String(data: Data(b), encoding: .utf16BigEndian) ?? ""
        case 2: return String(data: Data(b), encoding: .utf16BigEndian) ?? ""
        default: return String(decoding: b, as: UTF8.self)
        }
    }
}

public enum Bidi {
    /// True when strongly right-to-left letters (Hebrew, Arabic, Syriac, Thaana, N'Ko) dominate.
    public static func isPredominantlyRtl(_ text: String) -> Bool {
        var rtl = 0, ltr = 0
        for s in text.unicodeScalars {
            let v = s.value
            let isDigit = (0x0660...0x0669).contains(v) || (0x06F0...0x06F9).contains(v)
            let strongRtl = !isDigit && ((0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v)
                || (0x10800...0x10FFF).contains(v) || (0x1E800...0x1EFFF).contains(v))
            if strongRtl { if s.properties.isAlphabetic || s.properties.generalCategory == .otherLetter { rtl += 1 } }
            else if s.properties.isAlphabetic { ltr += 1 }
        }
        return rtl > ltr
    }
}

public enum LyricsPriority {
    public static let `default`: [LyricsSourceType] = [.externalLrc, .embeddedSynced, .embeddedPlain, .externalTxt, .online]
    public static func choose(_ available: Set<LyricsSourceType>, preferred: LyricsSourceType?) -> LyricsSourceType? {
        if let p = preferred, available.contains(p) { return p }
        return `default`.first { available.contains($0) }
    }
}
