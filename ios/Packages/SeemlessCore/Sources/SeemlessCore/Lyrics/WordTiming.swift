import Foundation

/// When the words of a line are probably sung, where the lyrics give only the time of the line. It is an estimate:
/// the line's time is shared out by the length of the words, at a pace somebody can sing.
public enum WordTiming {
    /// Seconds a syllable lasts at most, before the rest of the line's time counts as a pause.
    static let slowest = 0.42
    static let fastest = 0.12

    static func estimate(_ text: String, from: Int64, until: Int64?) -> [LyricWord] {
        let pieces = split(text), weights = pieces.map(weight), sum = weights.reduce(0, +)
        guard sum > 0 else { return [] }
        let room = until.map { Double($0 - from) / 1000 * 0.94 } ?? .infinity
        let length = max(min(room, sum * slowest), min(sum * fastest, until.map { Double($0 - from) / 1000 } ?? .infinity))
        var at = 0.0
        return zip(pieces, weights).map { p, w in
            let a = at / sum * length; at += w
            return LyricWord(startMs: from + Int64(a * 1000), endMs: from + Int64(at / sum * length * 1000), text: p)
        }
    }

    /// Words with the space after them; scripts written without spaces go by character.
    static func split(_ text: String) -> [String] {
        var out: [String] = [], word = ""
        for c in text {
            if c.isWhitespace { word.append(c); continue }
            if !word.isEmpty, word.last!.isWhitespace || isIdeograph(c) || word.last.map(isIdeograph) == true { out.append(word); word = "" }
            word.append(c)
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    /// About how many syllables: groups of vowels, or half the letters where vowels are not written.
    static func weight(_ word: String) -> Double {
        var groups = 0, letters = 0, vowel = false, other = 0
        for u in word.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars where u.properties.isAlphabetic {
            letters += 1
            if u.value < 0x250 {
                let v = "aeiouyæøœ".unicodeScalars.contains(u)
                if v && !vowel { groups += 1 }
                vowel = v
            } else { other += 1; vowel = false }
        }
        if letters == 0 { return word.contains { $0.isNumber } ? 1 : 0.25 }
        if other * 2 > letters { return word.contains(where: isIdeograph) ? 1 : max(1, Double(letters) / 2) }
        return Double(max(1, groups))
    }

    private static func isIdeograph(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
    }
}
