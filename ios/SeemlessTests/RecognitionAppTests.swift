import XCTest
import Combine
@testable import Seemless
import SeemlessCore

/// The Identify Song flow with a simulated matcher (no microphone, no Shazam service). These tests
/// prove the app's handling of each outcome — they do not prove that real recognition works.
final class RecognitionAppTests: XCTestCase {
    final class FakePlayer: PlaybackPausing { var isPlaying = true; var pauses = 0; var resumes = 0; func pause() { isPlaying = false; pauses += 1 }; func resume() { isPlaying = true; resumes += 1 } }
    final class FakePermission: MicrophonePermission {
        var state: MicrophoneAccess; let grant: Bool
        init(_ s: MicrophoneAccess, grant: Bool = true) { state = s; self.grant = grant }
        func request(_ done: @escaping (Bool) -> Void) { state = grant ? .granted : .denied; done(grant) }
    }
    final class FakeMatcher: SongMatcher {
        let result: Result<RecognizedMedia?, Error>
        var stopped = false
        init(_ r: Result<RecognizedMedia?, Error>) { result = r }
        func start(progress: @escaping (Double) -> Void, done: @escaping (Result<RecognizedMedia?, Error>) -> Void) throws {
            progress(0.5); DispatchQueue.main.async { done(self.result) }
        }
        func stop() { stopped = true }
    }

    private func library() throws -> LibraryModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)")
        let lib = try LibraryModel(directory: dir)
        lib.store.add(Track(fileName: "a.flac", title: "Midnight City", artist: "M83", durationMs: 1000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1))
        lib.refresh()
        return lib
    }
    private func service(_ lib: LibraryModel, _ player: FakePlayer, _ perm: FakePermission, _ r: Result<RecognizedMedia?, Error>) -> RecognitionService {
        RecognitionService(library: lib, player: player, makeMatcher: { FakeMatcher(r) }, permission: perm,
                           enrich: { m in ReconciledMetadata.reconcile(shazam: m, musicBrainz: [], matchedByISRC: false, iTunes: []) })
    }
    private func wait(_ s: RecognitionService, until: @escaping (RecognitionService.Phase) -> Bool) {
        let e = expectation(description: "phase")
        e.assertForOverFulfill = false
        let c = s.$phase.sink { if until($0) { e.fulfill() } }
        wait(for: [e], timeout: 5)
        c.cancel()
    }

    func testDeniedPermissionShowsHowToEnableIt() throws {
        let lib = try library(), p = FakePlayer()
        let s = service(lib, p, FakePermission(.denied), .success(nil))
        s.identify()
        XCTAssertEqual(s.phase, .denied)
        XCTAssertEqual(p.pauses, 0, "nothing paused without listening")
    }

    func testPermissionIsExplainedBeforeAsking() throws {
        let lib = try library(), p = FakePlayer()
        let s = service(lib, p, FakePermission(.undetermined, grant: false), .success(nil))
        s.identify()
        XCTAssertEqual(s.phase, .explainPermission)
        s.identify(confirmedExplanation: true)
        XCTAssertEqual(s.phase, .denied)
    }

    func testMatchIsLinkedToTheLibrarySongAndNotDuplicated() throws {
        let lib = try library(), p = FakePlayer()
        let media = RecognizedMedia(title: "Midnight City", artist: "M83", genres: ["Electronic"], isrc: "GBUM71111111")
        let s = service(lib, p, FakePermission(.granted), .success(media))
        s.identify()
        wait(s) { if case .result = $0 { return true }; return false }
        guard case .result(let id) = s.phase, let rec = s.record(id) else { return XCTFail() }
        XCTAssertEqual(rec.linkedTrackId, lib.tracks.first?.id, "linked to the existing song")
        XCTAssertEqual(lib.tracks.count, 1, "no new track")
        XCTAssertEqual(p.pauses, 1); XCTAssertEqual(p.resumes, 1, "own playback paused while listening and resumed after")
        XCTAssertEqual(s.reconciled[id]?.value(.genre), "Electronic")
        // the same song again within minutes: the same record
        s.identify()
        wait(s) { if case .result(let x) = $0 { return x == id }; return false }
        XCTAssertEqual(lib.store.recognitions.count, 1)
        // kept across a restart (and so in backups)
        lib.saveNow()
        let again = try LibraryModel(directory: lib.store.directory)
        XCTAssertEqual(again.store.recognitions.first?.media.isrc, "GBUM71111111")
    }

    func testNoMatchAndFailures() throws {
        let lib = try library()
        let a = service(lib, FakePlayer(), FakePermission(.granted), .success(nil))
        a.identify()
        wait(a) { $0 == .noMatch }
        let netErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let b = service(lib, FakePlayer(), FakePermission(.granted), .failure(netErr))
        b.identify()
        wait(b) { if case .failed = $0 { return true }; return false }
        if case .failed(let msg) = b.phase { XCTAssertTrue(msg.contains("internet"), msg) }
        XCTAssertTrue(lib.store.recognitions.isEmpty, "nothing saved without a match")
    }

    func testCancelStopsListening() throws {
        let lib = try library(), p = FakePlayer()
        var made: FakeMatcher?
        let s = RecognitionService(library: lib, player: p, makeMatcher: { let m = FakeMatcher(.success(nil)); made = m; return m }, permission: FakePermission(.granted), enrich: { _ in nil })
        s.identify()
        s.cancel()
        XCTAssertEqual(made?.stopped, true)
        XCTAssertEqual(s.phase, .idle)
        XCTAssertEqual(p.resumes, 1)
    }
}
