import Foundation

/// Which artist an album (and its songs) is listed under when its credit names several artists.
///
/// Priority:
/// 1. an explicit primary artist on the song (`Track.primaryArtist`, set by the user or from
///    structured metadata such as MusicBrainz artist credits);
/// 2. structured multi-value tags: the first of several artist values ("A; B", or values separated by
///    a NUL character as tag readers deliver them);
/// 3. the first credited artist of a collaboration ("A & B", "A, B", "A x B", "A with B", "A vs. B") —
///    but only when that first name is known in the library as an artist in its own right, so names
///    such as "Simon & Garfunkel", "Earth, Wind & Fire" or "AC/DC" are never broken up;
/// 4. otherwise the full credit, unchanged.
/// Featured artists ("A feat. B", "A (ft. B)") are never the primary artist. "Various Artists" stays a
/// compilation grouping. The full credit is always kept for display.
public struct PrimaryArtist: Sendable {
    let known: Set<String>
    /// Credits that were resolved already: a library has far fewer of them than songs, and is gone through many times.
    private let resolved = Memo<String, String?>()

    static let featuring = try! NSRegularExpression(pattern: #"\s*[\(\[]?\s*\b(feat\.?|ft\.?|featuring)\s+.*$"#, options: [.caseInsensitive])
    static let collaboration = [" & ", " and ", ", ", " x ", " × ", " vs. ", " vs ", " with ", " + "]
    static let compilations: Set<String> = ["various artists", "various", "va", "v a", "verschiedene interpreten", "artistes divers"]
    public static func isCompilation(_ name: String) -> Bool { compilations.contains(TextKey.fold(name)) }

    /// `tracks`: the whole library, so a name is "known" if it is credited alone somewhere.
    public init(tracks: [Track]) {
        var credits = Set<String>()
        for t in tracks {
            if let c = t.artist { credits.insert(c) }
            if let c = t.albumArtist { credits.insert(c) }
            if let c = t.primaryArtist { credits.insert(c) }
        }
        known = Set(credits.map { Self.key(Self.ordered(Self.withoutFeaturing($0)).first ?? $0) })
    }

    public static func key(_ name: String) -> String {
        var k = TextKey.fold(name)
        if k.hasPrefix("the ") { k.removeFirst(4) }
        return k
    }

    public static func withoutFeaturing(_ s: String) -> String {
        let r = NSRange(s.startIndex..., in: s)
        let out = featuring.stringByReplacingMatches(in: s, range: r, withTemplate: "")
        let t = out.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? s.trimmingCharacters(in: .whitespaces) : t
    }

    /// Values of a multi-value tag, in order.
    static func ordered(_ s: String) -> [String] {
        let parts = s.components(separatedBy: CharacterSet(charactersIn: "\u{0};")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? [s] : parts
    }

    /// Whether two credits of the *same song* can mean the same artist: equal without featured artists, or
    /// one names further artists after the other ("A" and "A, B & C"). Catalogues credit guests differently
    /// from files, so this is for comparing results, never for grouping the library.
    public static func sameLead(_ a: String, _ b: String) -> Bool {
        let x = ordered(withoutFeaturing(a))[0], y = ordered(withoutFeaturing(b))[0]
        if key(x) == key(y) { return true }
        func leads(_ short: String, _ long: String) -> Bool {
            collaboration.contains { sep in
                guard long.count > short.count + sep.count else { return false }
                var from = long.startIndex
                while let r = long.range(of: sep, options: .caseInsensitive, range: from..<long.endIndex) {
                    if key(String(long[..<r.lowerBound])) == key(short) { return true }
                    from = r.upperBound
                }
                return false
            }
        }
        return leads(x, y) || leads(y, x)
    }

    /// Every name (as a key) that leads this credit: "A, B & C" is led by "A", by "A, B" and by itself.
    /// A name whose key is among them is the `sameLead` as the credit.
    static func leadKeys(_ credit: String) -> Set<String> {
        let x = ordered(withoutFeaturing(credit))[0]
        var out: Set<String> = [key(x)]
        for sep in collaboration {
            var from = x.startIndex
            while let r = x.range(of: sep, options: .caseInsensitive, range: from..<x.endIndex) { out.insert(key(String(x[..<r.lowerBound]))); from = r.upperBound }
        }
        out.remove("")
        return out
    }

    /// The name the credit is listed under.
    public func resolve(_ credit: String?, explicit: String? = nil) -> String? {
        if let e = explicit?.trimmingCharacters(in: .whitespaces), !e.isEmpty { return e }
        guard let credit else { return nil }
        return resolved.value(credit) { lead(credit) }
    }
    private func lead(_ credit: String) -> String? {
        let raw = credit.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        if Self.compilations.contains(TextKey.fold(raw)) { return raw }
        let first = Self.ordered(Self.withoutFeaturing(raw))[0]
        // earliest collaboration separator
        var cut: Range<String.Index>?
        for sep in Self.collaboration {
            if let r = first.range(of: sep, options: .caseInsensitive), cut == nil || r.lowerBound < cut!.lowerBound { cut = r }
        }
        if let c = cut {
            let lead = String(first[..<c.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !lead.isEmpty, known.contains(Self.key(lead)), Self.key(lead) != Self.key(first) { return lead }
        }
        return first
    }
}
