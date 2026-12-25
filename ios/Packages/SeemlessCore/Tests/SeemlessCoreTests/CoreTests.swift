import XCTest
@testable import SeemlessCore

final class DecodingTests: XCTestCase {
    func testWavReadsAndSeeksExactly() throws {
        let src = try WavSource(url: LoopDetectionParityTests.fixture("groove.wav"))
        XCTAssertEqual(src.sampleRate, 22050)
        XCTAssertEqual(src.channels, 2)
        XCTAssertEqual(src.totalFrames, 705_600)
        let all = try src.readRegion(from: 0, frames: 30_000)
        let part = try src.readRegion(from: 12_345, frames: 100)
        XCTAssertEqual(Array(all[(12_345 * 2)..<(12_445 * 2)]), part)
        try src.seek(to: 705_600)
        var buf = [Float](repeating: 0, count: 64)
        XCTAssertEqual(try buf.withUnsafeMutableBufferPointer { try src.read(into: $0.baseAddress!, maxFrames: 32) }, 0, "end of file")
    }

    func testVorbisDecodesWholeFileAndSeeksSampleAccurately() throws {
        let url = LoopDetectionParityTests.fixture("groove.ogg")
        let src = try VorbisSource(url: url)
        XCTAssertEqual(src.sampleRate, 22050)
        XCTAssertEqual(src.channels, 2)
        XCTAssertEqual(src.totalFrames, 705_600)
        let all = try src.readRegion(from: 0, frames: 705_600)
        XCTAssertEqual(all.count, 705_600 * 2)
        for target in [1, 4_097, 100_000, 352_799, 700_000] as [Int64] {
            let part = try src.readRegion(from: target, frames: 256)
            XCTAssertEqual(Array(all[Int(target) * 2..<(Int(target) + 256) * 2]), part, "seek to \(target)")
        }
        XCTAssertTrue(src.comments.contains("TITLE=Groove Fixture"))
    }

    func testCorruptOggIsRejectedWithAMessage() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID()).ogg")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: tmp)
        XCTAssertThrowsError(try VorbisSource(url: tmp)) { XCTAssertFalse(($0 as? LocalizedError)?.errorDescription?.isEmpty ?? true) }
    }

    func testFlacTagsAndStreamInfo() throws {
        let (tags, info) = try XCTUnwrap(FlacTags.read(url: LoopDetectionParityTests.fixture("groove.flac")))
        XCTAssertEqual(tags.title, "Groove Fixture")
        XCTAssertEqual(tags.artist, "Seemless Tests")
        XCTAssertEqual(tags.album, "Fixtures")
        XCTAssertEqual(tags.trackNumber, 3)
        XCTAssertEqual(tags.year, 2026)
        XCTAssertEqual(info, FlacTags.StreamInfo(sampleRate: 22050, channels: 2, bitsPerSample: 16, totalFrames: 705_600))
        XCTAssertNil(FlacTags.read(url: LoopDetectionParityTests.fixture("groove.wav")), "not a FLAC file")
    }

    func testVorbisCommentParsing() {
        var t = TrackTags()
        t.apply(vorbisComments: ["title=A", "ARTIST=B", "TRACKNUMBER=7/12", "DATE=1999-01-01", "junk", "UNSYNCEDLYRICS=la la"])
        XCTAssertEqual(t.title, "A"); XCTAssertEqual(t.artist, "B"); XCTAssertEqual(t.trackNumber, 7); XCTAssertEqual(t.year, 1999)
        XCTAssertEqual(t.lyrics, "la la")
    }
}

final class RingBufferTests: XCTestCase {
    func testWrapAroundPreservesOrder() {
        let ring = FrameRingBuffer(capacityFrames: 100, channels: 2)
        var next: Float = 0, expect: Float = 0
        var tmp = [Float](repeating: 0, count: 2 * 37)
        for _ in 0..<500 {
            var block = [Float](repeating: 0, count: 2 * 23)
            for i in 0..<23 { block[2 * i] = next; block[2 * i + 1] = -next; next += 1 }
            var written = 0
            while written < 23 {
                written += block.withUnsafeBufferPointer { ring.write($0.baseAddress! + written * 2, frames: 23 - written) }
                let n = tmp.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: 37) }
                for i in 0..<n { XCTAssertEqual(tmp[2 * i], expect); XCTAssertEqual(tmp[2 * i + 1], -expect); expect += 1 }
            }
        }
        XCTAssertLessThanOrEqual(ring.availableToRead, 100)
    }

    func testFlushSkipsStaleAudio() {
        let ring = FrameRingBuffer(capacityFrames: 64, channels: 1)
        let stale = [Float](repeating: 1, count: 40), fresh = [Float](repeating: 2, count: 10)
        stale.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, frames: 40) }
        let from = ring.requestFlush()
        XCTAssertEqual(from, 40)
        fresh.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, frames: 10) }
        var out = [Float](repeating: 0, count: 64)
        let n = out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: 64) }
        XCTAssertEqual(n, 10)
        XCTAssertTrue(out.prefix(10).allSatisfy { $0 == 2 })
        XCTAssertEqual(ring.totalRead, 50)
    }

    func testPositionMap() {
        let m = PositionMap()
        m.addAnchor(outputFrame: 1_000, sourceFrame: 200)
        m.addAnchor(outputFrame: 1_800, sourceFrame: 200)
        XCTAssertEqual(m.sourceFrame(atOutput: 500), 500)
        XCTAssertEqual(m.sourceFrame(atOutput: 1_500), 700)
        XCTAssertEqual(m.sourceFrame(atOutput: 1_900), 300)
    }
}

final class CrossfadeTests: XCTestCase {
    func testConstantPowerForAnyCorrelation() {
        for rho in [0.0, 0.3, 0.7, 1.0] {
            for t in stride(from: 0.0, through: 1.0, by: 0.05) {
                XCTAssertEqual(Crossfade.expectedPower(t: t, rho: rho), 1.0, accuracy: 1e-9)
            }
        }
    }

    func testRecommendedLengths() {
        XCTAssertEqual(Crossfade.recommendedMs(rho: 1, loopMs: 10_000), 25)
        XCTAssertEqual(Crossfade.recommendedMs(rho: 0, loopMs: 10_000), 200)
        XCTAssertEqual(Crossfade.recommendedMs(rho: 0, loopMs: 100), 25)
    }
}

final class PersistenceTests: XCTestCase {
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("seemless-\(UUID())") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func sampleTrack(_ store: LibraryStore, name: String = "a.wav") throws -> Track {
        let url = store.musicDirectory.appendingPathComponent(name)
        try Data(repeating: 1, count: 100).write(to: url)
        return Track(fileName: name, title: "Song", artist: "Artist", durationMs: 60_000, format: "WAV", sampleRate: 44_100, channels: 2, fileSize: 100)
    }

    func testLoopsSurviveRestart() throws {
        let store = try LibraryStore(directory: dir)
        let t = try sampleTrack(store)
        store.add(t)
        let loop = SavedLoop(trackId: t.id, name: "Chorus", startFrame: 44_100, endFrame: 441_000, sampleRate: 44_100,
                             crossfadeMs: 40, correlation: 0.9, origin: .manual, trackTitle: t.title, trackArtist: t.artist)
        store.saveLoop(loop)
        store.saveLoop(SavedLoop(trackId: t.id, startFrame: 0, endFrame: 88_200, sampleRate: 44_100, crossfadeMs: 0,
                                 correlation: 1, origin: .detected, trackTitle: t.title, trackArtist: t.artist), select: false)
        store.markPlayed(t.id)
        var s = store.settings; s.playIntroOnce = false; store.settings = s
        try store.save()

        let reopened = try LibraryStore(directory: dir)
        XCTAssertEqual(reopened.tracks.count, 1)
        XCTAssertEqual(reopened.loops(for: t.id).count, 2)
        XCTAssertEqual(reopened.track(t.id)?.selectedLoopId, loop.id)
        XCTAssertEqual(reopened.loops(for: t.id).first?.name, "Chorus")
        XCTAssertEqual(reopened.recentlyPlayed().first?.id, t.id)
        XCTAssertFalse(reopened.settings.playIntroOnce)
    }

    func testMissingFileIsReportedNotCrashed() throws {
        let store = try LibraryStore(directory: dir)
        let t = try sampleTrack(store)
        store.add(t)
        XCTAssertTrue(store.isAvailable(t))
        try FileManager.default.removeItem(at: store.fileURL(for: t))
        XCTAssertFalse(store.isAvailable(t))
    }

    func testUnreadableLibraryIsKeptAsBackup() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("library.json"))
        let store = try LibraryStore(directory: dir)
        XCTAssertTrue(store.tracks.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("library-unreadable-") })
    }

    func testDeletingTrackKeepsItsLoopsUnlessAsked() throws {
        let store = try LibraryStore(directory: dir)
        let t = try sampleTrack(store)
        store.add(t)
        store.saveLoop(SavedLoop(trackId: t.id, startFrame: 0, endFrame: 44_100, sampleRate: 44_100, crossfadeMs: 0,
                                 correlation: 1, origin: .manual, trackTitle: t.title, trackArtist: nil))
        store.remove(t.id, deleteLoops: false)
        XCTAssertEqual(store.allLoops.count, 1, "the saved loop keeps the song's name")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(for: t).path))
    }

    func testLoopValidation() {
        XCTAssertNil(SavedLoop.validate(startFrame: 0, endFrame: 44_100, sampleRate: 44_100, totalFrames: 100_000))
        XCTAssertNotNil(SavedLoop.validate(startFrame: 500, endFrame: 400, sampleRate: 44_100, totalFrames: 100_000))
        XCTAssertNotNil(SavedLoop.validate(startFrame: 0, endFrame: 200_000, sampleRate: 44_100, totalFrames: 100_000))
        XCTAssertNotNil(SavedLoop.validate(startFrame: 0, endFrame: 100, sampleRate: 44_100, totalFrames: 100_000))
    }

    func testResolverPrefersChosenLoopThenBestDetected() throws {
        var t = Track(fileName: "x", title: "x", durationMs: 30_000, format: "WAV", sampleRate: 44_100, channels: 2, fileSize: 5)
        let cand = LoopCandidate(startFrame: 1_000, endFrame: 500_000, sampleRate: 44_100, score: 0.9,
                                 breakdown: ScoreBreakdown(timbre: 1, harmony: 1, energy: 1, seam: 1, beat: 1, length: 1, penalty: 1),
                                 seamCorrelation: 0.8, crossfadeMs: 50, beats: nil, explanation: "", coverage: 0.4)
        let result = LoopAnalysisResult(outcome: .found, candidates: [cand], sampleRate: 44_100, channels: 2, totalFrames: 1_323_000,
                                        tempoBpm: nil, tempoConfidence: 0, waveform: [], waveformHopSeconds: 0.05, analysisMillis: 1)
        let analysis = AnalysisRecord(trackId: t.id, fileSize: 5, result: result)
        var settings = PlayerSettings()
        // best detected loop, converted to a 48 kHz decoder
        let r1 = try XCTUnwrap(LoopResolver.resolve(track: t, loops: [], analysis: analysis, settings: settings, decodeRate: 48_000))
        XCTAssertEqual(r1.source, .detected(rank: 0))
        XCTAssertEqual(r1.region.startFrame, 1_088)
        XCTAssertEqual(r1.region.crossfadeFrames, 2_400)
        // a chosen saved loop wins
        let saved = SavedLoop(trackId: t.id, startFrame: 10, endFrame: 90_000, sampleRate: 44_100, crossfadeMs: 0, correlation: 1,
                              origin: .manual, trackTitle: "x", trackArtist: nil)
        t.selectedLoopId = saved.id
        XCTAssertEqual(LoopResolver.resolve(track: t, loops: [saved], analysis: analysis, settings: settings, decodeRate: 44_100)?.source, .saved(saved.id))
        // detected loops can be switched off; a changed file invalidates the analysis
        t.selectedLoopId = nil
        settings.useDetectedLoopByDefault = false
        XCTAssertNil(LoopResolver.resolve(track: t, loops: [], analysis: analysis, settings: settings, decodeRate: 44_100))
        settings.useDetectedLoopByDefault = true
        t.fileSize = 6
        XCTAssertNil(LoopResolver.resolve(track: t, loops: [], analysis: analysis, settings: settings, decodeRate: 44_100))
    }

    func testFormatTime() {
        XCTAssertEqual(formatTime(0), "0:00")
        XCTAssertEqual(formatTime(61_500), "1:01")
        XCTAssertEqual(formatTime(3_725_000), "1:02:05")
    }
}

final class ManualLoopToolsTests: XCTestCase {
    func testSeamMeasureAndCrossfade() throws {
        // a 100 Hz sine at 8 kHz: a loop of a whole number of periods has a perfectly matching seam
        let rate = 8_000
        let data = (0..<(rate * 20)).map { Float(sin(2 * Double.pi * 100 * Double($0) / Double(rate))) }
        let f: PcmSourceFactory = { ArrayPcmSource(data: data, channels: 1, sampleRate: rate) }
        let good = try ManualLoopTools.measureSeam(f, start: 8_000, end: 8_000 + 80 * 1_000)
        XCTAssertGreaterThan(good.correlation, 0.99)
        XCTAssertEqual(good.crossfadeMs, 25)
        let bad = try ManualLoopTools.measureSeam(f, start: 8_000, end: 8_000 + 80 * 1_000 + 40)
        XCTAssertLessThan(bad.correlation, 0)
        XCTAssertEqual(bad.crossfadeMs, 200)
    }

    func testZeroCrossingSnap() throws {
        let rate = 8_000
        let data = (0..<(rate * 2)).map { Float(sin(2 * Double.pi * 100 * Double($0) / Double(rate))) }
        let f: PcmSourceFactory = { ArrayPcmSource(data: data, channels: 1, sampleRate: rate) }
        // rising zero crossings every 80 samples (100 Hz at 8 kHz)
        XCTAssertEqual(Double(try ManualLoopTools.nearestZeroCrossing(f, frame: 1_603)), 1_600, accuracy: 1)
    }

    func testWaveformPeaks() throws {
        let data = (0..<10_000).map { $0 < 5_000 ? Float(0.5) : Float(-1) }
        let (peaks, total) = try WaveformBuilder.peaks({ ArrayPcmSource(data: data, channels: 1, sampleRate: 1_000) }, buckets: 10)
        XCTAssertEqual(total, 10_000)
        XCTAssertEqual(peaks, [0.5, 0.5, 0.5, 0.5, 0.5, 1, 1, 1, 1, 1])
    }
}
