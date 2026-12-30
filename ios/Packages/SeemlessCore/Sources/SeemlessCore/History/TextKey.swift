import Foundation

/// Normalised keys for artist, album and track names (port of core/text/TextKey.kt): "The Beatles",
/// "Beatles" and "the beatles " count once, "Björk" matches "Bjork", "Artist feat. Guest" counts for
/// Artist, and placeholders ("Unknown artist", "<unknown>") are not an artist.
public enum TextKey {
    private static let featuring = try! NSRegularExpression(pattern: #"\s+(feat\.?|ft\.?|featuring|with)\s+.*$"#, options: [.caseInsensitive])
    private static let bracketedFeat = try! NSRegularExpression(pattern: #"\s*[(\[]\s*(feat\.?|ft\.?|featuring)\s+[^)\]]*[)\]]"#, options: [.caseInsensitive])
    private static let nonWord = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}]+"#)
    private static let marks = try! NSRegularExpression(pattern: #"\p{M}+"#)
    private static let spaces = try! NSRegularExpression(pattern: #"\s+"#)
    private static let placeholders: Set<String> = ["", "unknown", "unknown artist", "unknown album", "various", "various artists", "va", "unknown title", "untitled", "track"]

    private static func replace(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }

    private static let folded = Memo<String, String>(), artists = Memo<String, String?>()

    public static func fold(_ s: String) -> String {
        if let plain = foldPlain(s) { return plain }
        // names come again and again, long texts (a song with all its fields) do not
        return s.utf8.count > 80 ? foldAny(s) : folded.value(s) { foldAny(s) }
    }

    /// The same result for plain ASCII text without Unicode tables and regular expressions; nil for other text.
    private static func foldPlain(_ s: String) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count + 8)
        var gap = false
        func space() { if !out.isEmpty { gap = true } }
        func put(_ c: UInt8) { if gap { out.append(32); gap = false }; out.append(c) }
        for c in s.utf8 {
            switch c {
            case 128...: return nil
            case 65...90: put(c + 32)
            case 97...122, 48...57: put(c)
            case 38: space(); put(97); put(110); put(100); space()   // "&" is read as "and"
            default: space()
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func foldAny(_ s: String) -> String {
        var x = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().decomposedStringWithCompatibilityMapping
        x = replace(marks, x, "")
        x = x.replacingOccurrences(of: "&", with: " and ")
        x = replace(nonWord, x, " ").trimmingCharacters(in: .whitespaces)
        return replace(spaces, x, " ")
    }

    public static func artist(_ name: String?) -> String? {
        guard let name else { return nil }
        return artists.value(name) { lead(name) }
    }
    private static func lead(_ name: String) -> String? {
        let first = name.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ";" || $0 == "/" || $0 == "\u{0}" }).first.map(String.init) ?? ""
        let primary = replace(featuring, replace(bracketedFeat, first, ""), "")
        var k = fold(primary)
        if k.hasPrefix("the ") { k.removeFirst(4) }
        if placeholders.contains(k) || name.trimmingCharacters(in: .whitespaces).hasPrefix("<") { return nil }
        return k
    }

    public static func album(_ artist: String?, _ album: String?) -> String? {
        guard let album else { return nil }
        let a = fold(album)
        if placeholders.contains(a) { return nil }
        return (self.artist(artist) ?? "?") + "\u{1}" + a
    }

    public static func title(_ t: String?) -> String { fold(replace(bracketedFeat, t ?? "", "")) }

    public static func track(_ artist: String?, _ title: String?) -> String { (self.artist(artist) ?? "?") + "\u{1}" + self.title(title) }

    public static func genre(_ g: String?) -> String? {
        guard let g else { return nil }
        let k = fold(g)
        return placeholders.contains(k) || k == "other" ? nil : k
    }
}
