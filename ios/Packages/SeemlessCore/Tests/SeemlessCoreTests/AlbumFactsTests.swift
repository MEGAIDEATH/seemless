import XCTest
@testable import SeemlessCore

final class AlbumFactsTests: XCTestCase {
    private func t(_ f: String, _ rate: Int, _ bits: Int?, ms: Int64 = 180_000) -> Track {
        Track(fileName: "x", title: "x", durationMs: ms, format: f, sampleRate: rate, channels: 2, bitDepth: bits, fileSize: 1)
    }

    func testQualityAndTechnicalLines() {
        XCTAssertEqual(AlbumFacts.quality([t("FLAC", 44_100, 16), t("FLAC", 44_100, 16)]), "Lossless")
        XCTAssertEqual(AlbumFacts.quality([t("FLAC", 96_000, 24)]), "Hi-Res Lossless")
        XCTAssertEqual(AlbumFacts.quality([t("MP3", 44_100, nil)]), "MP3")
        XCTAssertNil(AlbumFacts.quality([t("MP3", 44_100, nil), t("FLAC", 44_100, 16)]), "mixed formats are not labelled")
        XCTAssertEqual(AlbumFacts.technical([t("FLAC", 96_000, 24)]), "FLAC · 24-bit / 96 kHz")
        XCTAssertEqual(AlbumFacts.technical([t("AAC", 44_100, nil)]), "AAC · 44.1 kHz")
        XCTAssertNil(AlbumFacts.technical([]))
    }

    func testLength() {
        XCTAssertEqual(AlbumFacts.length(count: 1, durationMs: 185_000), "1 song, 3 minutes")
        XCTAssertEqual(AlbumFacts.length(count: 14, durationMs: 3_900_000), "14 songs, 1 hr 5 min")
        XCTAssertEqual(AlbumFacts.length(count: 1, durationMs: 30_000), "1 song, 30 seconds")
    }
}
