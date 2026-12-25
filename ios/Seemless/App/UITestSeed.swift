import Foundation
import UIKit
import SeemlessCore

/// For UI tests only: launched with `-uiTestSeed`, Seemless starts from a fresh library of short
/// generated tones with known tags and plain coloured test images (labelled "TEST"), so the tests can
/// check which album opens, layout and theme behaviour. Never used in normal launches.
enum UITestSeed {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestSeed") }

    struct Album { let title: String; let artist: String; let hue: CGFloat?; let songs: [String] }

    /// Alphabetical by title, so "the fourth album" in the default sort is "Delta Album".
    static let albums: [Album] = [
        Album(title: "Alpha Album", artist: "Ada Artist", hue: 0.0, songs: ["Alpha One", "Alpha Two"]),
        Album(title: "Bravo Album", artist: "Ada Artist", hue: 0.1, songs: ["Bravo One", "Bravo Two"]),
        Album(title: "Charlie Album", artist: "Ben Artist", hue: 0.25, songs: ["Charlie One", "Charlie Two"]),
        Album(title: "Delta Album", artist: "Cy Artist", hue: 0.4, songs: ["Delta One", "Delta Two", "Delta Three"]),
        Album(title: "Echo Album", artist: "Cy Artist", hue: nil, songs: ["Echo One"]),            // no artwork
        Album(title: "Greatest Hits", artist: "Dee Artist", hue: 0.6, songs: ["Dee Hit"]),         // same title,
        Album(title: "Greatest Hits", artist: "Eve Artist", hue: 0.75, songs: ["Eve Hit"]),        // different artists
    ]

    static func prepareIfRequested(directory: URL) {
        guard isActive else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: directory)
        guard let store = try? LibraryStore(directory: directory) else { return }
        try? fm.createDirectory(at: store.musicDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: store.artworkDirectory, withIntermediateDirectories: true)
        var added = 0.0
        for (ai, a) in albums.enumerated() {
            for (si, s) in a.songs.enumerated() {
                let name = "\(UUID().uuidString).wav"
                let wav = tone(seconds: 3, frequency: 220 + Double(ai * 40 + si * 10))
                try? wav.write(to: store.musicDirectory.appendingPathComponent(name))
                var t = Track(fileName: name, title: s, artist: a.artist, album: a.title, albumArtist: a.artist, genre: "Test", trackNumber: si + 1,
                              discNumber: 1, year: 2020 + ai, durationMs: 3000, format: "WAV", sampleRate: 44_100, channels: 1, bitDepth: 16,
                              fileSize: Int64(wav.count), hasArtwork: a.hue != nil, addedAt: Date(timeIntervalSince1970: 1_750_000_000 + added))
                added += 60
                if let hue = a.hue, let png = testImage(hue: hue, label: String(a.title.prefix(1))) {
                    try? png.write(to: store.artworkURL(for: t.id))
                }
                t.playCount = 0
                store.add(t)
            }
        }
        var s = store.settings
        s.analyzeOnPlay = false
        store.settings = s
        try? store.save()
    }

    static func tone(seconds: Double, frequency: Double) -> Data {
        let rate = 44_100, n = Int(Double(rate) * seconds)
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + n * 2); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(n * 2)
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n { samples[i] = Int16(sin(2 * .pi * frequency * Double(i) / Double(rate)) * 8000) }
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    static func testImage(hue: CGFloat, label: String) -> Data? {
        let size = CGSize(width: 300, height: 300)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).pngData { _ in
            UIColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 120), .foregroundColor: UIColor.white]
            (label as NSString).draw(at: CGPoint(x: 100, y: 70), withAttributes: attrs)
            ("TEST" as NSString).draw(at: CGPoint(x: 110, y: 230), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 28), .foregroundColor: UIColor.white])
        }
    }
}
