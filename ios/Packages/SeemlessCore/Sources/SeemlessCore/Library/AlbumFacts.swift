import Foundation

/// The facts an album page shows beside the songs, worked out from the files themselves.
public enum AlbumFacts {
    /// "FLAC · 24-bit / 96 kHz" (the most demanding song when they differ).
    public static func technical(_ tracks: [Track]) -> String? {
        guard !tracks.isEmpty else { return nil }
        let formats = Array(Set(tracks.map(\.format))).sorted()
        var parts = [formats.count == 1 ? formats[0] : formats.joined(separator: ", ")]
        let rate = tracks.map(\.sampleRate).max() ?? 0
        let bits = tracks.compactMap(\.bitDepth).max()
        let khz = Double(rate) / 1000
        let rateText = khz == khz.rounded() ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
        if rate > 0 { parts.append(bits.map { "\($0)-bit / \(rateText)" } ?? rateText) }
        return parts.joined(separator: " · ")
    }

    /// "12 songs, 48 minutes" / "1 song, 3 minutes" / "1 hr 5 min".
    public static func length(count: Int, durationMs: Int64) -> String {
        let songs = "\(count) song\(count == 1 ? "" : "s")"
        if durationMs < 60_000 {
            let s = Int((Double(durationMs) / 1000).rounded())
            return "\(songs), \(s) second\(s == 1 ? "" : "s")"
        }
        let m = Int((Double(durationMs) / 60_000).rounded())
        return "\(songs), " + (m >= 60 ? "\(m / 60) hr \(m % 60) min" : "\(m) minute\(m == 1 ? "" : "s")")
    }
}
