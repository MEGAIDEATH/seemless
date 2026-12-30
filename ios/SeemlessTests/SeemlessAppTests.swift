import XCTest
import UIKit
import AVFoundation
@testable import Seemless
import SeemlessCore

private func fixture(_ name: String) -> URL {
    let b = Bundle(for: DecoderTests.self)
    return b.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        ?? b.url(forResource: name, withExtension: nil, subdirectory: "CodecFixtures")!
}

private func readAll(_ src: PcmSource) throws -> [Float] {
    try src.readRegion(from: 0, frames: Int(max(src.totalFrames, 0)) + 4096)
}

/// Decoding through iOS's own decoders (and stb_vorbis for Ogg): formats, lengths, exactness, seeking.
final class DecoderTests: XCTestCase {
    func testLosslessFormatsDecodeBitExactAndSeekExactly() throws {
        let reference = try readAll(WavSource(url: fixture("groove.wav")))
        for name in ["groove.flac", "groove_alac.m4a", "groove.wav"] {
            let src = try Decoders.open(fixture(name))
            XCTAssertEqual(src.sampleRate, 22_050, name)
            XCTAssertEqual(src.channels, 2, name)
            XCTAssertEqual(src.totalFrames, 705_600, name)
            let all = try readAll(src)
            XCTAssertEqual(all.count, reference.count, name)
            var maxDiff: Float = 0
            for i in 0..<min(all.count, reference.count) { maxDiff = max(maxDiff, abs(all[i] - reference[i])) }
            XCTAssertLessThan(maxDiff, 1e-6, "\(name) differs from the WAV by \(maxDiff)")
            for target: Int64 in [1, 4_097, 123_456, 352_799, 700_000] {
                let part = try src.readRegion(from: target, frames: 512)
                XCTAssertEqual(part, Array(reference[Int(target) * 2..<(Int(target) + 512) * 2]), "\(name) seek to \(target)")
            }
        }
    }

    func testLossyFormatsDecodeWithCorrectLengthAndConsistentSeeks() throws {
        for name in ["groove.mp3", "groove_aac.m4a", "groove.ogg"] {
            let src = try Decoders.open(fixture(name))
            XCTAssertEqual(src.sampleRate, 22_050, name)
            XCTAssertEqual(src.channels, 2, name)
            XCTAssertEqual(Double(src.totalFrames), 705_600, accuracy: 2_400, "\(name) length (encoder padding)")
            let all = try readAll(src)
            for target: Int64 in [50_000, 352_800] {
                let part = try src.readRegion(from: target, frames: 1_024)
                let ref = Array(all[Int(target) * 2..<(Int(target) + 1_024) * 2])
                let corr = Crossfade.correlation(toMono(part, channels: 2), toMono(ref, channels: 2))
                XCTAssertGreaterThan(corr, 0.999, "\(name): audio after seeking to \(target) does not match sequential decoding (r=\(corr))")
            }
        }
    }

    func testUndecodableFileIsRejected() {
        XCTAssertThrowsError(try Decoders.probe(fixture("not_audio.mp3")))
    }

    /// iOS's FLAC decoder gives the same samples as the WAV, so Smart Loop must find exactly the loops
    /// the Kotlin detector found (goldens.json).
    func testLoopDetectionThroughCoreAudioMatchesKotlin() throws {
        struct G: Decodable { struct C: Decodable { let start: Int64; let end: Int64; let score: Double }; let candidates: [C] }
        let goldens = try JSONDecoder().decode([String: G].self, from: Data(contentsOf: fixture("goldens.json")))
        let r = try LoopAnalyzer().analyze(Decoders.factory(fixture("groove.flac")))
        let g = try XCTUnwrap(goldens["groove"])
        XCTAssertEqual(r.candidates.map(\.startFrame), g.candidates.map(\.start))
        XCTAssertEqual(r.candidates.map(\.endFrame), g.candidates.map(\.end))
        for (c, e) in zip(r.candidates, g.candidates) { XCTAssertEqual(c.score, e.score, accuracy: 1e-6) }
    }
}

final class ImportTests: XCTestCase {
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID())") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testImportReadsTagsAndCopiesTheFile() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac"), fixture("groove.mp3"), fixture("groove_aac.m4a"), fixture("groove.ogg"), fixture("not_audio.mp3")]) { added in
            XCTAssertEqual(added.count, 4)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 60)
        func titled(_ s: String) -> Track? { lib.tracks.first { $0.title == s } }
        let flac = try XCTUnwrap(lib.tracks.first { $0.format == "FLAC" })
        XCTAssertEqual(flac.title, "Groove Fixture")
        XCTAssertEqual(flac.artist, "Seemless Tests")
        XCTAssertEqual(flac.album, "Fixtures")
        XCTAssertEqual(flac.trackNumber, 3)
        XCTAssertEqual(flac.durationMs, 32_000)
        XCTAssertEqual(flac.bitDepth, 16)
        XCTAssertEqual(titled("Groove MP3")?.format, "MP3")
        XCTAssertEqual(titled("Groove AAC")?.format, "AAC")
        XCTAssertEqual(titled("Groove AAC")?.lyrics, "[00:02.00]First line\n[00:04.00]Second line", "embedded lyrics are read")
        XCTAssertTrue(lib.tracks.contains { $0.format.hasPrefix("Ogg Vorbis") })
        for t in lib.tracks { XCTAssertTrue(lib.isAvailable(t), "\(t.title) was copied into the library") }
        XCTAssertTrue(lib.importMessages.contains { $0.contains("not_audio.mp3") }, "the bad file is reported: \(lib.importMessages)")
        let music = try FileManager.default.contentsOfDirectory(atPath: lib.store.musicDirectory.path)
        XCTAssertEqual(music.count, 4, "the rejected file's copy was removed")
    }

    func testLibraryAndLoopsSurviveRestartAndMissingFilesAreHandled() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let t = try XCTUnwrap(lib.tracks.first)
        lib.saveLoop(SavedLoop(trackId: t.id, name: "Phrase", startFrame: 44_100, endFrame: 396_900, sampleRate: 22_050, crossfadeMs: 25,
                               correlation: 0.9, origin: .manual, trackTitle: t.title, trackArtist: t.artist))
        lib.saveNow()

        let again = try LibraryModel(directory: dir)
        XCTAssertEqual(again.tracks.count, 1)
        XCTAssertEqual(again.loops.first?.name, "Phrase")
        XCTAssertEqual(again.track(t.id)?.selectedLoopId, again.loops.first?.id)

        try FileManager.default.removeItem(at: again.fileURL(t))
        XCTAssertFalse(again.isAvailable(t))
        let analysis = AnalysisService(library: again)
        let player = PlayerController(library: again, analysis: analysis, engine: PlaybackEngine(manualRendering: true))
        player.play(again.tracks, startAt: 0)
        XCTAssertNotNil(player.errorMessage, "a missing file is reported, not played")
        XCTAssertNil(player.current)
    }
}

/// The real engine graph (producer thread → ring → AVAudioSourceNode → mixer), rendered offline.
final class EngineAudioTests: XCTestCase {
    private func bestLoop() throws -> LoopRegion {
        let r = try LoopAnalyzer().analyze(Decoders.factory(fixture("groove.flac")))
        let c = try XCTUnwrap(r.candidates.first)
        return LoopRegion(startFrame: c.startFrame, endFrame: c.endFrame, crossfadeFrames: c.crossfadeMs * c.sampleRate / 1000, correlation: c.seamCorrelation)
    }

    /// 3 minutes of looping: the position cycles inside the loop, no dropouts, and no seam is louder
    /// (as a sample step) than the music itself.
    func testLoopPlaysSeamlesslyForMinutes() throws {
        let region = try bestLoop()
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 0, region: region, loopEnabled: true)
        try engine.play()
        let outRate = engine.engine.manualRenderingFormat.sampleRate
        let block: AVAudioFrameCount = 2048
        var prevPos: Int64 = -1, wraps = 0, prev: Float = 0, peak: Float = 0
        var blockSteps: [Float] = [], wrapBlocks: Set<Int> = []
        let blocks = Int(180 * outRate) / Int(block)
        for b in 0..<blocks {
            let buf = try engine.renderOffline(frames: block)
            let ch = buf.floatChannelData![0]
            var m: Float = 0
            for i in 0..<Int(buf.frameLength) {
                m = max(m, abs(ch[i] - prev)); prev = ch[i]
                peak = max(peak, abs(ch[i]))
            }
            blockSteps.append(m)
            let pos = engine.currentFrame
            if prevPos >= 0 && pos < prevPos - 22_050 { wraps += 1; wrapBlocks.formUnion([b - 2, b - 1, b, b + 1]) }
            prevPos = pos
            if engine.reachedEnd { XCTFail("the track ended although the loop is on"); break }
        }
        XCTAssertEqual(engine.underruns.value, 0, "dropouts while rendering")
        XCTAssertGreaterThan(peak, 0.1, "audio is playing")
        let loopSec = Double(region.lengthFrames) / 22_050
        let expectedWraps = Int((180 - Double(region.endFrame) / 22_050) / loopSec) + 1
        XCTAssertEqual(wraps, expectedWraps, "loop repetitions in 3 minutes")
        XCTAssertGreaterThanOrEqual(engine.currentFrame, region.startFrame - Int64(region.crossfadeFrames))
        XCTAssertLessThanOrEqual(engine.currentFrame, region.endFrame)
        // a click at a seam would be a step above the music's own largest sample steps
        let seamMax = blockSteps.enumerated().filter { wrapBlocks.contains($0.offset) }.map(\.element).max() ?? 0
        let bodyMax = blockSteps.enumerated().filter { !wrapBlocks.contains($0.offset) }.map(\.element).max() ?? 0
        XCTAssertLessThanOrEqual(seamMax, bodyMax * 1.05, "seam step \(seamMax) vs music \(bodyMax)")
        print("METRIC engine-loop: repetitions=\(wraps) underruns=\(engine.underruns.value) seamMaxStep=\(seamMax) musicMaxStep=\(bodyMax) loopSeconds=\(loopSec)")
    }

    func testTurningTheLoopOffPlaysToTheEnd() throws {
        let region = try bestLoop()
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 0, region: region, loopEnabled: true)
        try engine.play()
        for _ in 0..<200 { _ = try engine.renderOffline(frames: 2048) }
        engine.setLoop(region, enabled: false)
        var ended = false
        for _ in 0..<2000 {
            _ = try engine.renderOffline(frames: 2048)
            if engine.reachedEnd { ended = true; break }
        }
        XCTAssertTrue(ended, "playback reached the end of the song after the loop was turned off")
    }

    func testSeekMovesThePlayhead() throws {
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 0, region: nil, loopEnabled: false)
        try engine.play()
        for _ in 0..<20 { _ = try engine.renderOffline(frames: 2048) }
        engine.seek(toFrame: 400_000)
        for _ in 0..<5 { _ = try engine.renderOffline(frames: 2048) }
        // 5 × 2048 output frames at 44.1 kHz ≈ 5120 source frames at 22.05 kHz (plus resampler latency)
        XCTAssertEqual(Double(engine.currentFrame), 405_120, accuracy: 1_500)
    }

    func testPausedEngineIsSilent() throws {
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 100_000, region: nil, loopEnabled: false)
        try engine.play()
        for _ in 0..<5 { _ = try engine.renderOffline(frames: 2048) }
        engine.pause()
        let before = engine.currentFrame
        // the mixer's sample-rate converter still holds a few milliseconds of audio: let it drain
        _ = try engine.renderOffline(frames: 2048)
        var peak: Float = 0
        for _ in 0..<10 {
            let b = try engine.renderOffline(frames: 2048)
            for i in 0..<Int(b.frameLength) { peak = max(peak, abs(b.floatChannelData![0][i])) }
        }
        XCTAssertLessThan(peak, 0.01)
        XCTAssertEqual(engine.currentFrame, before, "the playhead does not move while paused")
    }
}

/// The artwork shown is always the current song's, whatever order loads finish in.
final class ArtworkLoaderTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()
    private func img(_ w: CGFloat) -> UIImage { UIGraphicsImageRenderer(size: CGSize(width: w, height: w)).image { _ in } }

    /// Fetches complete only when the test says so, in any order.
    final class ManualFetch {
        var pending: [UUID: (UIImage?) -> Void] = [:]
        func fetch(_ id: UUID, _ px: Int, _ done: @escaping (UIImage?) -> Void) { pending[id] = done }
        func finish(_ id: UUID, _ image: UIImage?) { pending.removeValue(forKey: id)?(image) }
    }

    func testSlowPreviousLoadCannotOverwriteNextSong() {
        let l = ArtworkLoader(), f = ManualFetch()
        let imgB = img(2)
        l.request(trackId: a, hasArtwork: true, px: 96, revision: 0, cached: { _, _ in nil }, fetch: f.fetch)
        l.request(trackId: b, hasArtwork: true, px: 96, revision: 0, cached: { id, _ in id == self.b ? imgB : nil }, fetch: f.fetch)
        XCTAssertEqual(l.shownTrackId, b)
        f.finish(a, img(1))                          // A finishes last
        XCTAssertEqual(l.shownTrackId, b); XCTAssertTrue(l.image === imgB)
    }

    func testNextSongWithoutArtworkShowsPlaceholder() {
        let l = ArtworkLoader(), f = ManualFetch()
        l.request(trackId: a, hasArtwork: true, px: 96, revision: 0, cached: { _, _ in nil }, fetch: f.fetch)
        f.finish(a, img(1))
        XCTAssertEqual(l.shownTrackId, a)
        l.request(trackId: b, hasArtwork: false, px: 96, revision: 0, cached: { _, _ in nil }, fetch: f.fetch)
        XCTAssertNil(l.image); XCTAssertNil(l.shownTrackId)
    }

    func testSameAlbumArtworkStillBelongsToTheNewSong() {
        let l = ArtworkLoader(), f = ManualFetch()
        let shared = img(3) // both songs carry the same picture
        l.request(trackId: a, hasArtwork: true, px: 96, revision: 0, cached: { _, _ in shared }, fetch: f.fetch)
        l.request(trackId: b, hasArtwork: true, px: 96, revision: 0, cached: { _, _ in shared }, fetch: f.fetch)
        XCTAssertEqual(l.shownTrackId, b)
    }

    func testRapidSkippingEndsOnTheLastSong() {
        let l = ArtworkLoader(), f = ManualFetch()
        for id in [a, b, c] { l.request(trackId: id, hasArtwork: true, px: 96, revision: 0, cached: { _, _ in nil }, fetch: f.fetch) }
        XCTAssertNil(l.image, "no earlier song's artwork while the last one loads")
        let imgC = img(4)
        f.finish(c, imgC); f.finish(a, img(1)); f.finish(b, img(2))
        XCTAssertEqual(l.shownTrackId, c); XCTAssertTrue(l.image === imgC)
    }

    func testEditedArtworkReloads() {
        let l = ArtworkLoader(), f = ManualFetch()
        l.request(trackId: a, hasArtwork: true, px: 96, revision: 0, cached: { _, _ in nil }, fetch: f.fetch)
        f.finish(a, img(1))
        l.request(trackId: a, hasArtwork: true, px: 96, revision: 1, cached: { _, _ in nil }, fetch: f.fetch)
        let edited = img(5)
        f.finish(a, edited)
        XCTAssertTrue(l.image === edited)
    }
}

/// Animated artwork: real files, decoded by ImageIO exactly as the app does.
final class AnimatedArtworkTests: XCTestCase {
    // 16×16, three frames (red, green, blue), 100 ms each — made with Pillow.
    private let webp = Data(base64Encoded: "UklGRrQAAABXRUJQVlA4WAoAAAACAAAADwAADwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAA8AAA8AAGQAAAJWUDhMDwAAAC8PwAMABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAA8AAA8AAGQAAABWUDhMDwAAAC8PwAMAB9D/iP4HIqL/AQBBTk1GKAAAAAAAAAAAAA8AAA8AAGQAAABWUDhMDwAAAC8PwAMABxDR//4HIqL/AQA=")!
    private let gif = Data(base64Encoded: "R0lGODlhEAAQAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAEAAQAAAIHQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFgQEBACH5BAEKAAEALAAAAAAQABAAgQD/AAAAAAAAAAAAAAgdAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWBAQEAIfkEAQoAAQAsAAAAABAAEACBAAD/AAAAAAAAAAAACB0AAQgcSLCgwYMIEypcyLChw4cQI0qcSLGixYEBAQA7")!

    func testAnimatedGIFDecodesAllFrames() throws {
        let a = try XCTUnwrap(ArtworkStore.animation(data: gif, maxPixel: 64))
        XCTAssertEqual(a.frames.count, 3)
        XCTAssertEqual(a.duration, 0.3, accuracy: 0.05)
    }

    func testAnimatedWebPDecodesAllFrames() throws {
        let a = try XCTUnwrap(ArtworkStore.animation(data: webp, maxPixel: 64), "ImageIO did not decode the animated WebP")
        XCTAssertEqual(a.frames.count, 3)
        XCTAssertEqual(a.duration, 0.3, accuracy: 0.05)
    }

    func testStillImageIsNotAnimated() {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { c in UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        XCTAssertNil(ArtworkStore.animation(data: png, maxPixel: 64))
    }

    func testPaletteFromArtworkIsCachedPerKey() {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { c in UIColor.blue.setFill(); c.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        let a = PaletteCache.shared.palette(for: img, key: "test#blue")
        XCTAssertGreaterThan(a.primary.b, 0.7)
        XCTAssertEqual(PaletteCache.shared.cached("test#blue"), a)
        XCTAssertEqual(PaletteCache.shared.palette(for: nil, key: "test#none"), .fallback)
    }

    func testAGIFBecomesAClipThatIsKeptAndRemoved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.gif"); try gif.write(to: file)
        let p = try await ClipMaker.pick(file)
        let clip = AVURLAsset(url: try XCTUnwrap(p.clip)), length = try await clip.load(.duration)
        XCTAssertEqual(length.seconds, 0.3, accuracy: 0.12)
        let sound = try await clip.loadTracks(withMediaType: .audio); XCTAssertTrue(sound.isEmpty)
        // the clip can be cut again like a video, also without sound
        let again = try await ClipMaker.pick(try XCTUnwrap(p.clip)); XCTAssertNotNil(again.clip)
        let own = OwnArtwork(), id = UUID(); own.configure(directory: dir)
        try own.keep(.playlist(id), p)
        let later = OwnArtwork(); later.configure(directory: dir)
        let kept = try XCTUnwrap(later.clip(.playlist(id))); XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        later.remove(.playlist(id)); XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path)); XCTAssertFalse(later.has(.playlist(id)))
    }

    func testATallPictureKeepsItsShapeAndGetsASquare() throws {
        let i = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 600)).image { c in UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 300, height: 600)) }
        var p = try XCTUnwrap(PickedArtwork(image: i))
        XCTAssertEqual(p.aspect, 0.5, accuracy: 0.01); XCTAssertFalse(p.isSquare)
        p.choose(0); XCTAssertEqual(p.preview.size.width, p.preview.size.height, accuracy: 1)
    }
}
