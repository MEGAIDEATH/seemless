import XCTest
@testable import SeemlessCore

/// The Swift tag writer produces byte-identical files to the Kotlin one, keeps the audio intact and
/// reads back what was written.
final class TagWriterTests: XCTestCase {
    private let pic = EmbeddedPicture(mimeType: "image/png", data: Data((0..<300).map { UInt8(truncatingIfNeeded: $0 * 7) }))
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bin") }

    func testOutputIsIdenticalToKotlin() throws {
        let url = Bundle.module.url(forResource: "tag_goldens", withExtension: "json", subdirectory: "Fixtures")!
        let gold = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: String]
        let cases: [(String, [TagField: String?], EmbeddedPicture?)] = [
            ("groove.flac", [.title: "Nouveau titre é", .artist: nil, .genre: "Ambient", .year: "2026"], nil),
            ("groove.flac", [.albumArtist: "Various"], pic),
            ("tagged.mp3", [.title: "New Title ñ", .albumArtist: "Various", .year: "2026"], nil),
            ("tagged.mp3", [.artist: "  "], pic),
        ]
        for (i, c) in cases.enumerated() {
            let out = tmp()
            try TagWriter.write(LoopDetectionParityTests.fixture(c.0), to: out, edits: c.1, picture: c.2)
            XCTAssertEqual(MD5.hex([UInt8](try Data(contentsOf: out))), gold["\(i)"], "case \(i) (\(c.0))")
        }
    }

    func testFlacReadBackAndAudioUntouched() throws {
        let src = LoopDetectionParityTests.fixture("groove.flac"), out = tmp()
        try TagWriter.write(src, to: out, edits: [.title: "Edited", .artist: nil, .track: "4/9"])
        let r = try XCTUnwrap(FlacTags.read(url: out))
        XCTAssertEqual(r.0.title, "Edited"); XCTAssertNil(r.0.artist); XCTAssertEqual(r.0.album, "Fixtures")
        let before = try XCTUnwrap(FlacTags.read(url: src))
        XCTAssertEqual(r.1?.totalFrames, before.1?.totalFrames)
        // the audio frames that follow the metadata are byte-identical
        let a = try Data(contentsOf: src), b = try Data(contentsOf: out)
        XCTAssertEqual(a.suffix(500_000), b.suffix(500_000))
    }

    func testAudioVerificationDetectsChanges() throws {
        for name in ["groove.flac", "tagged.mp3"] {
            let src = LoopDetectionParityTests.fixture(name), out = tmp()
            try TagWriter.write(src, to: out, edits: [.title: "Verified", .composer: "Someone"], picture: pic)
            XCTAssertTrue(TagWriter.sameAudio(src, out), name)
            var bytes = try Data(contentsOf: out)
            bytes[bytes.count - 100] ^= 0xFF
            let broken = tmp(); try bytes.write(to: broken)
            XCTAssertFalse(TagWriter.sameAudio(src, broken), "\(name): a changed audio byte is caught")
        }
    }

    func testUnsupportedFormatsAreRefused() {
        XCTAssertFalse(TagWriter.canWrite(LoopDetectionParityTests.fixture("groove.wav")))
        XCTAssertThrowsError(try TagWriter.write(LoopDetectionParityTests.fixture("groove.ogg"), to: tmp(), edits: [.title: "x"]))
        XCTAssertTrue(TagWriter.canWrite(LoopDetectionParityTests.fixture("tagged.mp3")))
    }

    func testReplayGainTagsBecomeALoudnessMeasurement() {
        var t = TrackTags()
        t.apply(vorbisComments: ["REPLAYGAIN_TRACK_GAIN=-6.20 dB", "REPLAYGAIN_TRACK_PEAK=0.988", "replaygain_album_gain=-7 dB"])
        XCTAssertEqual(t.replayGainTrack, -6.2); XCTAssertEqual(t.replayGainTrackPeak, 0.988); XCTAssertEqual(t.replayGainAlbum, -7)
        let l = LoudnessNormalization.fromReplayGain(gainDb: t.replayGainTrack!, peakLinear: t.replayGainTrackPeak)
        XCTAssertEqual(l.integratedLufs, -11.8, accuracy: 1e-9)
        XCTAssertEqual(LoudnessNormalization.gainDb(l), -6.2, accuracy: 1e-9)
    }
}
