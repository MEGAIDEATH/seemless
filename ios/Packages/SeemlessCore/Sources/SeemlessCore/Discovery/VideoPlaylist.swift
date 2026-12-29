import Foundation

/// The two kinds of playlist an HTTP Live Streaming video has (RFC 8216), as far as saving a short, unprotected clip
/// needs them: which sizes there are, and which pieces make up one of them.
public enum VideoPlaylist {
    public struct Variant: Equatable, Sendable {
        public let url: URL, width: Int, height: Int, bandwidth: Int, codecs: String
    }
    public struct Piece: Equatable, Sendable {
        public let url: URL
        /// Bytes of the file; nil: all of it.
        public let range: Range<Int>?
    }

    public static func variants(_ text: String, at base: URL) -> [Variant] {
        var out: [Variant] = [], waiting: [String: String]?
        for line in lines(text) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") { waiting = attributes(line) }
            else if !line.hasPrefix("#"), let a = waiting {
                waiting = nil
                let size = (a["RESOLUTION"] ?? "").split(separator: "x").compactMap { Int($0) }
                guard let u = secure(line, base), size.count == 2 else { continue }
                out.append(Variant(url: u, width: size[0], height: size[1], bandwidth: Int(a["AVERAGE-BANDWIDTH"] ?? a["BANDWIDTH"] ?? "") ?? 0, codecs: a["CODECS"] ?? ""))
            }
        }
        return out
    }

    /// The smallest one that is sharp at `pixels` across, else the largest. HDR is left out: a cover must not outshine the page.
    public static func choose(_ all: [Variant], pixels: Int) -> Variant? {
        let plain = all.filter { !$0.codecs.contains("dvh") }
        let l = plain.isEmpty ? all : plain
        let fit = l.filter { min($0.width, $0.height) >= pixels }
        let size = fit.map { min($0.width, $0.height) }.min() ?? l.map { min($0.width, $0.height) }.max()
        return l.filter { min($0.width, $0.height) == size }.min { $0.bandwidth < $1.bandwidth }
    }

    /// The pieces in order, the header first. Nil for a protected video, one without an end, or one whose pieces cannot
    /// simply be joined (only fragmented MP4 can).
    public static func pieces(_ text: String, at base: URL) -> [Piece]? {
        var out: [Piece] = [], range: String?, ends: [URL: Int] = [:], header = false, ended = false
        func piece(_ uri: String, _ r: String?) -> Piece? {
            guard let u = secure(uri, base) else { return nil }
            guard let r else { return Piece(url: u, range: nil) }
            let n = r.split(separator: "@").compactMap { Int($0) }
            guard let length = n.first, length > 0 else { return nil }
            let from = n.count > 1 ? n[1] : ends[u] ?? 0
            guard from >= 0, length < 1 << 30, from < 1 << 40 else { return nil }
            ends[u] = from + length
            return Piece(url: u, range: from..<(from + length))
        }
        for line in lines(text) {
            if line.hasPrefix("#EXT-X-KEY:") { if attributes(line)["METHOD"] != "NONE" { return nil } }
            else if line.hasPrefix("#EXT-X-MAP:") {
                let a = attributes(line)
                guard !header, let uri = a["URI"], let p = piece(uri, a["BYTERANGE"]) else { return nil }
                out.append(p); header = true
            }
            else if line.hasPrefix("#EXT-X-BYTERANGE:") { range = String(line.dropFirst("#EXT-X-BYTERANGE:".count)) }
            else if line == "#EXT-X-ENDLIST" { ended = true }
            else if !line.hasPrefix("#") { guard let p = piece(line, range) else { return nil }; out.append(p); range = nil }
        }
        return header && ended && out.count > 1 ? joined(out) : nil
    }

    /// Neighbouring ranges of one file are one request.
    private static func joined(_ l: [Piece]) -> [Piece] {
        l.reduce(into: []) { out, p in
            if let a = out.last, a.url == p.url, let x = a.range, let y = p.range, x.upperBound == y.lowerBound { out[out.count - 1] = Piece(url: a.url, range: x.lowerBound..<y.upperBound) } else { out.append(p) }
        }
    }
    private static func secure(_ s: String, _ base: URL) -> URL? { URL(string: s, relativeTo: base)?.absoluteURL.scheme == "https" ? URL(string: s, relativeTo: base)!.absoluteURL : nil }
    private static func lines(_ t: String) -> [String] { t.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    /// `A=1,B="x,y"` after the first colon.
    static func attributes(_ line: String) -> [String: String] {
        var out: [String: String] = [:], name = "", value = "", inValue = false, quoted = false
        func done() { if !name.isEmpty { out[name.trimmingCharacters(in: .whitespaces)] = value }; name = ""; value = ""; inValue = false }
        for c in line.drop(while: { $0 != ":" }).dropFirst() {
            if c == "\"" { quoted.toggle() } else if c == ",", !quoted { done() } else if c == "=", !inValue { inValue = true } else if inValue { value.append(c) } else { name.append(c) }
        }
        done()
        return out
    }
}
