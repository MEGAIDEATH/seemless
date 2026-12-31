import Foundation
import UIKit
import AVFoundation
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

    /// A library as large as a real one (11,000 songs without files, with lyrics), to see that no page keeps the user waiting.
    static var isMany: Bool { isActive && ProcessInfo.processInfo.arguments.contains("-uiTestMany") }
    private static func addMany(_ store: LibraryStore) {
        let words = ["love", "night", "blue", "river", "sun", "moon", "fire", "heart", "summer", "road", "ghost", "light", "paper", "glass", "city", "rain"].map(\.capitalized)
        let text = (0..<40).map { "Line \($0) of a song in a large library" }.joined(separator: "\n")
        for i in 0..<11_000 {
            let album = i / 12, artist = album / 4
            let title = "\(words[i % 16]) \(words[(i / 16) % 16]) \(i)"
            var t = Track(fileName: "many-\(i).wav", title: title, artist: "\(words[artist % 16]) Artist \(artist)", album: "\(words[album % 16]) Album \(album)", durationMs: 200_000,
                          format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1_000, hasArtwork: false, addedAt: Date(timeIntervalSince1970: 1_600_000_000 + Double(i)))
            t.genre = words[album % 16]; t.trackNumber = i % 12 + 1; t.year = 1990 + album % 30; t.lyrics = text
            store.add(t)
        }
    }

    static func prepareIfRequested(directory: URL) {
        guard isActive else { return }
        let fm = FileManager.default
        for k in ["tagFix.byItself", "motion.on", "motion.wifi", "motion.room"] { UserDefaults.standard.removeObject(forKey: k) }
        try? fm.removeItem(at: directory)
        try? fm.removeItem(at: LibraryModel.filesDirectory())
        guard let store = try? LibraryStore(directory: directory) else { return }
        try? fm.createDirectory(at: store.musicDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: store.artworkDirectory, withIntermediateDirectories: true)
        var added = 0.0
        for (ai, a) in albums.enumerated() {
            for (si, s) in a.songs.enumerated() {
                let name = "\(UUID().uuidString).wav"
                // the artwork test watches these play on by themselves: long enough to observe each one
                let seconds: Double = ["Delta Album", "Echo Album"].contains(a.title) || a.artist == "Eve Artist" ? 8 : 3
                let wav = tone(seconds: seconds, frequency: 220 + Double(ai * 40 + si * 10))
                try? wav.write(to: store.musicDirectory.appendingPathComponent(name))
                var t = Track(fileName: name, title: s, artist: a.artist, album: a.title, albumArtist: a.artist, genre: "Test", trackNumber: si + 1,
                              discNumber: 1, year: 2020 + ai, durationMs: Int64(seconds * 1000), format: "WAV", sampleRate: 44_100, channels: 1, bitDepth: 16,
                              fileSize: Int64(wav.count), hasArtwork: a.hue != nil, addedAt: Date(timeIntervalSince1970: 1_750_000_000 + added))
                added += 60
                if let hue = a.hue, let png = testImage(hue: hue, label: String(a.title.prefix(1))) {
                    try? png.write(to: store.artworkURL(for: t.id))
                }
                t.playCount = 0
                // synced lyrics on the first song, so the Lyrics screen can be seen and photographed
                if s == "Alpha One" {
                    t.lyrics = "[00:00.00]Every line here is a test\n[00:00.80]Sung over a single tone\n[00:01.60]The lyrics follow the song\n[00:02.40]And light up one by one"
                }
                // these hold the time of every word
                if a.title == "Delta Album" {
                    t.lyrics = "[00:00.20]<00:00.20>Every <00:01.00>word <00:02.00>has <00:03.00>its <00:03.80>time\n[00:04.50]<00:04.50>And <00:05.20>brightens <00:06.20>when <00:07.00>sung"
                }
                store.add(t)
            }
        }
        // names that do not fit on one line, only for the test that watches them move
        if ProcessInfo.processInfo.arguments.contains("-uiTestMarquee"), let png = testImage(hue: 0.55, label: "L") {
            let name = "\(UUID().uuidString).wav", wav = tone(seconds: 40, frequency: 260)
            try? wav.write(to: store.musicDirectory.appendingPathComponent(name))
            let t = Track(fileName: name, title: "A Very Long Song Title That Does Not Fit on One Line", artist: "An Artist With a Rather Long Name and Friends",
                          album: "Long Names", albumArtist: "Lee Artist", genre: "Test", trackNumber: 1, discNumber: 1, year: 2021, durationMs: 40_000, format: "WAV",
                          sampleRate: 44_100, channels: 1, bitDepth: 16, fileSize: Int64(wav.count), hasArtwork: true, addedAt: Date(timeIntervalSince1970: 1_730_000_000))
            try? png.write(to: store.artworkURL(for: t.id)); store.add(t)
        }
        // filler so every list scrolls: 25 songs (titles sort last), 12 albums, 20 playlists, listening history
        let fillerAlbums = (1...12).map { String(format: "Zeta Album %02d", $0) }
        var ids: [UUID] = []
        for i in 1...25 {
            let name = "\(UUID().uuidString).wav"
            let wav = tone(seconds: 3, frequency: 300 + Double(i * 7))
            try? wav.write(to: store.musicDirectory.appendingPathComponent(name))
            let album = i <= 12 ? fillerAlbums[i - 1] : "Alpha Album"
            let artist = i <= 12 ? "Zed Artist" : "Ada Artist"
            let t = Track(fileName: name, title: String(format: "Zulu %02d", i), artist: artist, album: album, albumArtist: artist, genre: "Test",
                          trackNumber: 10 + i, discNumber: 1, year: 2010, durationMs: 3000, format: "WAV", sampleRate: 44_100, channels: 1, bitDepth: 16,
                          fileSize: Int64(wav.count), hasArtwork: false, addedAt: Date(timeIntervalSince1970: 1_740_000_000 + Double(i)))
            store.add(t); ids.append(t.id)
        }
        for i in 1...20 {
            let p = store.createPlaylist(String(format: "Playlist %02d", i), trackIds: Array(ids.prefix(i % 5 + 1)), createdAt: Date(timeIntervalSince1970: 1_750_000_000 + Double(i) * 60))
            if i == 3 { store.setPlaylistFavorite(p.id, true) }
            // a tall picture and a clip the user chose
            if ProcessInfo.processInfo.arguments.contains("-uiTestOwnArtwork"), i >= 19, let made = framed(i == 20 ? CGSize(width: 900, height: 1500) : CGSize(width: 900, height: 900)) {
                var own = made
                if i == 19 { let u = fm.temporaryDirectory.appendingPathComponent("own.mp4"); try? clip.write(to: u); own.clip = u }
                let id = UUID(); try? own.square.write(to: store.artworkURL(for: id)); store.updatePlaylist(p.id) { $0.artworkId = id }
                OwnArtwork.shared.configure(directory: directory); try? OwnArtwork.shared.set(.playlist(p.id), own)
            }
        }
        if let history = try? HistoryStore(directory: directory) {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            for (i, t) in store.tracks.prefix(30).enumerated() {
                history.add(ListenRecord(trackKey: "seed-\(i)", title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre,
                                         startedAt: now - Int64(i + 1) * 600_000, utcOffsetSeconds: TimeZone.current.secondsFromGMT(), listenedMs: 3000,
                                         durationMs: 3000, completed: true, skipped: false, localTrackId: t.id))
            }
            try? history.save()
        }
        if isMany { addMany(store) }
        var s = store.settings
        s.analyzeOnPlay = false
        if isMany || Stalls.shared.counts { s.theme = .cosmic }
        if UITestCatalogue.isActive { s.onlineDiscovery = true }
        store.settings = s
        try? store.save()
    }

    /// A picture with a frame and marks in its corners, to see whether anything of it is cut.
    private static func framed(_ size: CGSize) -> PickedArtwork? {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return PickedArtwork(image: UIGraphicsImageRenderer(size: size, format: f).image { c in
            let g = CGGradient(colorsSpace: nil, colors: [UIColor.systemOrange.cgColor, UIColor.systemTeal.cgColor] as CFArray, locations: nil)!
            c.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            UIColor.white.setStroke(); c.cgContext.setLineWidth(24); c.cgContext.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 30, dy: 30))
            c.cgContext.strokeEllipse(in: CGRect(x: size.width / 2 - 200, y: size.height / 2 - 200, width: 400, height: 400))
        })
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

    /// A silent clip of two seconds in which a white dot goes round: stands for an animated cover.
    static let clip: Data = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4"), side = 360, frames = 24
        defer { try? FileManager.default.removeItem(at: url) }
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return Data() }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side])
        let to = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side])
        w.add(input)
        guard w.startWriting() else { return Data() }
        w.startSession(atSourceTime: .zero)
        for n in 0..<frames {
            for _ in 0..<400 where !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
            var made: CVPixelBuffer?
            guard let pool = to.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let b = made else { return Data() }
            CVPixelBufferLockBaseAddress(b, [])
            if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: side, height: side, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                c.setFillColor(UIColor.systemIndigo.cgColor); c.fill(CGRect(x: 0, y: 0, width: side, height: side))
                let a = Double(n) / Double(frames) * 2 * .pi
                c.setFillColor(UIColor.white.cgColor); c.fillEllipse(in: CGRect(x: 180 + cos(a) * 100 - 30, y: 180 + sin(a) * 100 - 30, width: 60, height: 60))
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            to.append(b, withPresentationTime: CMTime(value: Int64(n), timescale: 12))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        w.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 20)
        return (try? Data(contentsOf: url)) ?? Data()
    }()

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
