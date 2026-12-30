import Foundation
import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import SeemlessCore

/// Pictures in their full shape and moving covers the user chose for playlists, albums, songs and artists. The square cover used everywhere small is
/// kept where it always was (the song's artwork, the playlist's picture); this adds what a square cannot hold.
final class OwnArtwork: ObservableObject {
    static let shared = OwnArtwork()
    enum Subject: Hashable {
        case playlist(UUID), album(AlbumID), song(UUID), artist(String)
        var key: String {
            switch self { case .playlist(let i): return "playlist:\(i.uuidString)"; case .album(let a): return "album:\(a.raw)"; case .song(let i): return "song:\(i.uuidString)"; case .artist(let k): return "artist:\(k)" }
        }
    }
    struct Entry: Codable, Equatable { var picture: String?; var clip: String?; var aspect: Double }
    @Published private(set) var entries: [String: Entry] = [:]
    private var folder: URL?

    func configure(directory: URL) {
        let f = directory.appendingPathComponent("OwnArtwork", isDirectory: true)
        folder = f
        entries = (try? Data(contentsOf: f.appendingPathComponent("index.json"))).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func has(_ s: Subject) -> Bool { entries[s.key] != nil }
    func picture(_ s: Subject) -> URL? { entries[s.key]?.picture.flatMap(url) }
    func clip(_ s: Subject) -> URL? { entries[s.key]?.clip.flatMap(url) }
    func aspect(_ s: Subject) -> CGFloat? { entries[s.key].map { CGFloat($0.aspect) } }
    private func url(_ name: String) -> URL? { folder.map { $0.appendingPathComponent(name) } }

    /// A still square needs nothing beside the small cover.
    func keep(_ s: Subject, _ p: PickedArtwork) throws { if p.isSquare && p.clip == nil { remove(s) } else { try set(s, p) } }

    /// Replaces what was there.
    func set(_ s: Subject, _ p: PickedArtwork) throws {
        guard let folder else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        var e = Entry(picture: id + ".jpg", clip: nil, aspect: Double(p.aspect))
        do {
            try p.full.write(to: folder.appendingPathComponent(id + ".jpg"), options: .atomic)
            if let c = p.clip { try FileManager.default.copyItem(at: c, to: folder.appendingPathComponent(id + ".mp4")); e.clip = id + ".mp4" }
        } catch {
            for x in [".jpg", ".mp4"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(id + x)) }
            throw error
        }
        let old = entries[s.key]
        entries[s.key] = e
        do { try save() } catch { entries[s.key] = old; throw error }
        delete(old)
    }

    func remove(_ s: Subject) {
        guard let old = entries.removeValue(forKey: s.key) else { return }
        try? save(); delete(old)
    }

    /// An album that was renamed keeps what was chosen for it.
    func move(_ a: Subject, to b: Subject) {
        guard a != b, let e = entries.removeValue(forKey: a.key) else { return }
        let old = entries[b.key]
        entries[b.key] = e; try? save(); delete(old)
    }

    private func delete(_ e: Entry?) { for n in [e?.picture, e?.clip] { if let u = n.flatMap(url) { try? FileManager.default.removeItem(at: u) } } }
    private func save() throws { if let folder { try JSONEncoder().encode(entries).write(to: folder.appendingPathComponent("index.json"), options: .atomic) } }
}

/// What the user picked, ready to be kept.
struct PickedArtwork {
    /// The whole picture (of a video: its first one), as JPEG.
    let full: Data
    let aspect: CGFloat
    /// The part chosen for small covers, as JPEG.
    var square: Data
    var preview: UIImage
    /// A silent MP4 in the temporary folder.
    var clip: URL?
    var isSquare: Bool { abs(aspect - 1) < 0.02 }

    init?(image: UIImage, clip: URL? = nil) {
        guard image.size.width > 0, image.size.height > 0, let f = ArtworkNormalizer.jpeg(image, maxPixel: 1600), let u = UIImage(data: f), let s = Self.cut(u, at: 0.5) else { return nil }
        full = f; aspect = u.size.width / u.size.height; self.clip = clip; square = s.0; preview = s.1
    }

    /// The square at `at` (0: left or top, 1: right or bottom).
    mutating func choose(_ at: CGFloat) { if let u = UIImage(data: full), let s = Self.cut(u, at: at) { square = s.0; preview = s.1 } }

    static func cut(_ u: UIImage, at: CGFloat) -> (Data, UIImage)? {
        let w = u.size.width * u.scale, h = u.size.height * u.scale, side = min(w, h), out = min(side, 1200), k = out / side
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        let i = UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: f).image { _ in
            u.draw(in: CGRect(x: -(w - side) * at * k, y: -(h - side) * at * k, width: w * k, height: h * k))
        }
        return i.jpegData(compressionQuality: 0.88).map { ($0, i) }
    }
}

/// Makes a silent MP4 of at most 30 seconds from a video or a moving picture (GIF, animated WebP, PNG or HEIC).
enum ClipMaker {
    static let longest = 30.0
    enum Problem: LocalizedError {
        case unreadable, failed(String)
        var errorDescription: String? {
            switch self { case .unreadable: return "The iPhone cannot play this file. Use MP4, MOV or GIF."; case .failed(let s): return "The video could not be prepared. \(s)" }
        }
    }

    static func pick(_ url: URL) async throws -> PickedArtwork {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 {
            guard let still = ArtworkStore.decode(url, maxPixel: 1600) else { throw Problem.unreadable }
            let type = CGImageSourceGetType(src).flatMap { UTType($0 as String) }
            // a HEIC photo may hold several pictures without being an animation
            let moves = CGImageSourceGetCount(src) > 1 && type != .heic && type != .tiff && type != .ico
            let clip = moves ? try await movie(from: src) : nil
            guard let p = PickedArtwork(image: still, clip: clip) else { throw Problem.unreadable }
            return p
        }
        let clip = try await movie(from: url)
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: clip))
        g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: 1600, height: 1600)
        guard let cg = try? await g.image(at: .zero).image, let p = PickedArtwork(image: UIImage(cgImage: cg), clip: clip) else { throw Problem.unreadable }
        return p
    }

    private static func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4") }

    static func movie(from url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let v = try? await asset.loadTracks(withMediaType: .video).first, let length = try? await asset.load(.duration), length.seconds > 0.05 else { throw Problem.unreadable }
        // only the picture: the sound is left out
        let c = AVMutableComposition()
        guard let t = c.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Problem.unreadable }
        try t.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(length, CMTime(seconds: longest, preferredTimescale: 600))), of: v, at: .zero)
        t.preferredTransform = (try? await v.load(.preferredTransform)) ?? .identity
        guard let e = AVAssetExportSession(asset: c, presetName: AVAssetExportPreset1280x720) else { throw Problem.unreadable }
        let out = temporary()
        e.outputURL = out; e.outputFileType = .mp4; e.shouldOptimizeForNetworkUse = false
        await e.export()
        guard e.status == .completed else { throw Problem.failed(e.error?.localizedDescription ?? "") }
        return out
    }

    /// The pictures of an animation with their own lengths.
    static func movie(from src: CGImageSource) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 960]
            func frame(_ i: Int) -> CGImage? { CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) }
            guard let first = frame(0) else { throw Problem.unreadable }
            // H.264 wants even sides
            let w = max(16, first.width / 2 * 2), h = max(16, first.height / 2 * 2), out = temporary()
            let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
            input.expectsMediaDataInRealTime = false
            let into = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                                 kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
            guard writer.canAdd(input) else { throw Problem.unreadable }
            writer.add(input)
            guard writer.startWriting() else { throw Problem.failed(writer.error?.localizedDescription ?? "") }
            writer.startSession(atSourceTime: .zero)
            var at = 0.0
            for i in 0..<CGImageSourceGetCount(src) where at < longest {
                try autoreleasepool {
                    guard let g = i == 0 ? first : frame(i), let pool = into.pixelBufferPool else { return }
                    var b: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
                    guard let b else { return }
                    CVPixelBufferLockBaseAddress(b, [])
                    if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                        c.setFillColor(UIColor.black.cgColor); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
                        c.draw(g, in: CGRect(x: 0, y: 0, width: w, height: h))
                    }
                    CVPixelBufferUnlockBaseAddress(b, [])
                    while !input.isReadyForMoreMediaData { if writer.status != .writing { throw Problem.failed(writer.error?.localizedDescription ?? "") }; Thread.sleep(forTimeInterval: 0.005) }
                    into.append(b, withPresentationTime: CMTime(seconds: at, preferredTimescale: 600))
                    at += ArtworkStore.frameDelay(src, i)
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(seconds: min(at, longest), preferredTimescale: 600))
            await writer.finishWriting()
            guard writer.status == .completed else { throw Problem.failed(writer.error?.localizedDescription ?? "") }
            return out
        }.value
    }
}
