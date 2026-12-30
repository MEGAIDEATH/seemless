import AVFoundation
import XCTest
@testable import Seemless

/// The moving planet of a mix's page: a silent clip, made once, and work that was cut short goes on where it stopped.
final class MixClipTests: XCTestCase {
    func testAClipIsMadeOnceAndGoesOnAfterAPause() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clips-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clips = MixClips(folder: folder, size: 128, rate: 10, seconds: 3, rest: 0.02)
        let first = Task { await clips.clip("rotation") }
        try await Task.sleep(nanoseconds: 150_000_000)
        first.cancel()
        let cut = await first.value
        XCTAssertNil(cut, "closing the page stops the work")

        let made = await clips.clip("rotation")
        let url = try XCTUnwrap(made)
        let asset = AVURLAsset(url: url)
        let length = try await asset.load(.duration), video = try await asset.loadTracks(withMediaType: .video), sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(length.seconds, 3, accuracy: 0.15)
        XCTAssertEqual(video.count, 1); XCTAssertTrue(sound.isEmpty)
        let size = try await XCTUnwrap(video.first).load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 128, height: 128))

        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let again = await clips.clip("rotation")
        XCTAssertEqual(again, url)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, date, "not drawn again")
    }
}
