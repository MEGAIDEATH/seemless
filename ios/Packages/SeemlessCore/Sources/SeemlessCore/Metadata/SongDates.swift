import Foundation

/// The dates of a recording, kept apart so that an old song on a new edition does not look new. Each is as
/// exact as its source: "1973", "1973-03" or "1973-03-01".
public struct SongDates: Codable, Equatable, Hashable, Sendable {
    /// First released, on any edition.
    public var original: String?
    /// This edition's release.
    public var release: String?
    public var recorded: String?
    /// Named as a reissue or remaster by the source.
    public var reissue: String?
    public init(original: String? = nil, release: String? = nil, recorded: String? = nil, reissue: String? = nil) {
        self.original = original; self.release = release; self.recorded = recorded; self.reissue = reissue
    }
    public var isEmpty: Bool { original == nil && release == nil && recorded == nil && reissue == nil }
    public var originalYear: Int? { Self.year(original) }
    /// The edition came out in a later year than the song.
    public var isLaterEdition: Bool {
        guard let o = originalYear, let r = Self.year(reissue ?? release) else { return false }
        return r > o
    }

    public static func year(_ s: String?) -> Int? { s.flatMap { Int($0.prefix(4)) } }

    /// "1973-03-01T00:00:00Z", "1973/03/01", "1973.3.1" or "19730301" as "1973-03-01"; nil for anything that is no date.
    public static func normalize(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        var parts = raw.prefix { $0 != "T" && $0 != " " }.split(whereSeparator: { "-/.".contains($0) }).map(String.init)
        if parts.count == 1, parts[0].count == 8, parts[0].allSatisfy(\.isASCIIDigit) { let s = parts[0]; parts = [String(s.prefix(4)), String(s.dropFirst(4).prefix(2)), String(s.suffix(2))] }
        guard let first = parts.first, first.count == 4, let y = Int(first), (1000...2999).contains(y) else { return nil }
        guard parts.count > 1, let m = Int(parts[1]), (1...12).contains(m) else { return first }
        guard parts.count > 2, let d = Int(parts[2]), (1...31).contains(d) else { return String(format: "%04d-%02d", y, m) }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// For people: "1 March 1973", "March 1973" or "1973".
    public static func display(_ s: String?, locale: Locale = .current) -> String? {
        guard let s = normalize(s) else { return nil }
        let p = s.split(separator: "-").compactMap { Int($0) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        guard p.count > 1, let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p.count > 2 ? p[2] : 1)) else { return s }
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = locale
        f.setLocalizedDateFormatFromTemplate(p.count > 2 ? "dMMMMy" : "MMMMy")
        return f.string(from: d)
    }
}

extension Character { var isASCIIDigit: Bool { isASCII && isNumber } }

public enum Genres {
    /// Several genres in one value are separated by ";" (or a zero byte in ID3). "/" and "," stay: they are part of names
    /// such as "Hip-Hop/Rap".
    public static func split(_ s: String?) -> [String] {
        var seen = Set<String>()
        return (s ?? "").split(whereSeparator: { $0 == ";" || $0 == "\0" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
    public static func join(_ g: [String]) -> String? { g.isEmpty ? nil : g.joined(separator: "; ") }

    /// ID3's numbered genres (the original 80 and Winamp's additions).
    static let id3 = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
        "Folk", "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival", "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
        "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam", "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle", "Duet", "Punk Rock", "Drum Solo", "A Cappella", "Euro-House", "Dance Hall"]

    /// An ID3 genre: "Rock", "17", "(17)", "(17)(26)", "(17)Rock", "17\0Electronic".
    static func fromID3(_ raw: String) -> [String] {
        var out: [String] = []
        for part in raw.split(whereSeparator: { $0 == "\0" || $0 == ";" }) {
            var s = part.trimmingCharacters(in: .whitespaces)[...]
            var numbered: [String] = []
            while s.hasPrefix("("), !s.hasPrefix("(("), let end = s.firstIndex(of: ")") {
                let code = String(s[s.index(after: s.startIndex)..<end])
                if let n = Int(code) { if id3.indices.contains(n) { numbered.append(id3[n]) } }
                else if code == "RX" { numbered.append("Remix") } else if code == "CR" { numbered.append("Cover") } else { break }
                s = s[s.index(after: end)...]
            }
            if s.hasPrefix("((") { s = s.dropFirst() }
            let text = s.trimmingCharacters(in: .whitespaces)
            // words after a number refine it: "(17)Indie Rock" is Indie Rock
            if text.isEmpty { out += numbered }
            else if numbered.isEmpty, let n = Int(text) { if id3.indices.contains(n) { out.append(id3[n]) } }
            else { out += numbered.dropLast(); out.append(text) }
        }
        return split(out.joined(separator: ";"))
    }
}
