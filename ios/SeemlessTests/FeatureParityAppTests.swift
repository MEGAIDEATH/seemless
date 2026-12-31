import XCTest
import AVFoundation
import UIKit
@testable import Seemless
import SeemlessCore

private func fixture(_ name: String) -> URL {
    let b = Bundle(for: EngineChainTests.self)
    return b.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        ?? b.url(forResource: name, withExtension: nil, subdirectory: "CodecFixtures")!
}

/// Gapless hand-over, AutoMix, equalizer and visualizer through the real engine graph (offline).
final class EngineChainTests: XCTestCase {
    func testGaplessNextTrackThroughTheEngine() throws {
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 650_000, region: nil, loopEnabled: false, token: 1)
        XCTAssertTrue(engine.setNext(token: 2, factory: Decoders.factory(fixture("groove.wav")), gain: 1, plan: nil, beatSec: 0.5))
        try engine.play()
        var advanced: Int64?
        for _ in 0..<200 {
            _ = try engine.renderOffline(frames: 2048)
            for e in engine.heardEvents() { if case .advanced(1, 2, let f) = e { advanced = f } }
            if advanced != nil && engine.currentFrame > 20_000 { break }
        }
        XCTAssertNotNil(advanced, "the next song took over")
        XCTAssertEqual(engine.heardToken, 2)
        XCTAssertFalse(engine.reachedEnd)
        XCTAssertEqual(engine.underruns.value, 0)
        XCTAssertGreaterThan(engine.currentFrame, 0)
        XCTAssertLessThan(engine.currentFrame, 200_000, "position is the new song's")
    }

    func testAutoMixTransitionThroughTheEngine() throws {
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 22_050 * 20, region: nil, loopEnabled: false, token: 1)
        let plan = MixPlan(style: .crossfade, bypass: nil, outStartSec: 22, inStartSec: 1, overlapSec: 4, stretch: 1, bassSwap: false, compatibility: 0.5, explanation: "test")
        XCTAssertTrue(engine.setNext(token: 2, factory: Decoders.factory(fixture("groove.wav")), gain: 1, plan: plan, beatSec: 0.5))
        try engine.play()
        var seen: [String] = []
        for _ in 0..<300 {
            _ = try engine.renderOffline(frames: 2048)
            for e in engine.heardEvents() {
                switch e {
                case .mixStarted: seen.append("start")
                case .advanced: seen.append("advance")
                case .mixEnded: seen.append("end")
                default: break
                }
            }
            if seen.contains("end") { break }
        }
        XCTAssertEqual(seen, ["start", "advance", "end"])
        XCTAssertEqual(engine.heardToken, 2)
        XCTAssertEqual(Double(engine.currentFrame) / 22_050, 5, accuracy: 0.6, "B continues from its mix-in point plus the overlap")
    }

    func testEqualizerAndVisualizerRun() throws {
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        var p = EqProfile.flat; p.gainsDb[0] = 12; p.gainsDb[1] = 12; p.clippingProtection = true
        engine.setEqualizer(p)
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 0, region: nil, loopEnabled: false)
        try engine.play()
        var peak: Float = 0
        for _ in 0..<40 {
            let b = try engine.renderOffline(frames: 2048)
            for i in 0..<Int(b.frameLength) { peak = max(peak, abs(b.floatChannelData![0][i])) }
        }
        XCTAssertLessThanOrEqual(peak, 1.0, "clipping protection keeps boosted bands under full scale")
        let sp = try XCTUnwrap(engine.spectrum)
        XCTAssertTrue(sp.update())
        XCTAssertGreaterThan(sp.levels.max() ?? 0, 0.2, "the visualizer sees the real audio")
    }
}

/// Listening history, counts, achievements and scrobble queue from real playback events.
final class ListeningAppTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("seemless-listen-\(UUID().uuidString)") }

    func testListensAreCountedOnceAndQueuedForScrobbling() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let t = try XCTUnwrap(lib.tracks.first)
        lib.settings.listenBrainzEnabled = true
        let ls = ListeningService(library: lib)
        ls.trackStarted(t, playing: true, previousEnd: .stopped)
        Thread.sleep(forTimeInterval: 0.3)
        ls.loopPass()
        Thread.sleep(forTimeInterval: 0.1)
        ls.stopped(.userNext)
        ls.stopped(.userNext) // a duplicate callback adds nothing
        XCTAssertEqual(lib.history.records.count, 2, "the loop pass and the rest are separate listens")
        XCTAssertEqual(lib.history.records.filter { $0.loopPass == 1 }.count, 1)
        XCTAssertEqual(lib.track(t.id)?.playCount, 1, "only the completed pass is a meaningful play")
        XCTAssertEqual(lib.history.scrobbleQueue.pendingCount, 0, "a 32 s song heard for a moment is not eligible")
        lib.saveNow()
        let again = try LibraryModel(directory: dir)
        XCTAssertEqual(again.history.records.count, 2)
    }

    func testTagEditKeepsOriginalAndCanRevert() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac"), fixture("groove_aac.m4a")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let flac = try XCTUnwrap(lib.tracks.first { $0.format == "FLAC" })
        var tags = flac.tagSnapshot; tags.title = "Edited Title"; tags.artist = nil
        guard case .writtenToFile = try lib.editTags(flac.id, to: tags) else { return XCTFail("FLAC is rewritten") }
        XCTAssertEqual(lib.track(flac.id)?.title, "Edited Title")
        let read = try XCTUnwrap(FlacTags.read(url: lib.fileURL(lib.track(flac.id)!)))
        XCTAssertEqual(read.0.title, "Edited Title"); XCTAssertNil(read.0.artist)
        XCTAssertEqual(read.1?.totalFrames, 705_600, "audio intact")
        _ = try lib.revertTags(flac.id)
        XCTAssertEqual(lib.track(flac.id)?.title, "Groove Fixture")
        let m4a = try XCTUnwrap(lib.tracks.first { $0.format != "FLAC" })
        var t2 = m4a.tagSnapshot; t2.title = "Library Only"
        guard case .savedInLibraryOnly = try lib.editTags(m4a.id, to: t2) else { return XCTFail("M4A edits stay in the library") }
        XCTAssertEqual(lib.track(m4a.id)?.title, "Library Only", "the edit is not dropped")
    }

    func testPlaylistsAndSmartPlaylistsPersist() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac"), fixture("groove.mp3")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let ids = lib.tracks.map(\.id)
        let p = lib.createPlaylist("Road", trackIds: ids)
        lib.movePlaylistItems(p.id, from: IndexSet(integer: 1), to: 0)
        // the Edit page: its order counts, and a song that came in while it was open stays
        do {
            let q = lib.createPlaylist("Arranged", trackIds: []), l = (0..<4).map { _ in UUID() }
            lib.setPlaylistSongs(q.id, [l[0], l[1], l[2]], instead: [])
            lib.setPlaylistSongs(q.id, [l[2], l[0]], instead: [l[0], l[1]])
            XCTAssertEqual(lib.playlists.first { $0.id == q.id }?.trackIds, [l[2], l[0]])
            lib.setPlaylistSongs(q.id, [l[2], l[0], l[3]], instead: [l[2], l[0]])
            lib.setPlaylistSongs(q.id, [l[0], l[2]], instead: [l[2], l[0]])
            XCTAssertEqual(lib.playlists.first { $0.id == q.id }?.trackIds, [l[0], l[2], l[3]])
            lib.deletePlaylist(q.id)
        }
        lib.toggleFavorite(ids[0])
        lib.saveSmartPlaylist(SmartPlaylist(id: "u1", name: "MP3s", matchAll: true, rules: [SmartRule(.format, .is, "MP3")]))
        lib.saveNow()
        let again = try LibraryModel(directory: dir)
        XCTAssertEqual(again.playlists.first?.trackIds, [ids[1], ids[0]])
        XCTAssertEqual(again.evaluate(SmartPlaylists.builtIn.first { $0.id == "b:fav" }!).map(\.id), [ids[0]])
        XCTAssertEqual(again.evaluate(again.smartPlaylists[0]).count, 1)
    }

    /// A favourite album says nothing about its songs, and stays one when the album is renamed.
    /// Behind the music nothing is sorted or mixed again; it is done once when the app is open again.
    func testNothingIsWorkedOutAgainInTheBackground() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = try LibraryModel(directory: dir), governor = ResourceGovernor.shared
        defer { governor.setInBackground(false) }
        lib.updateAll { $0.add(Track(fileName: "a.mp3", title: "One", artist: "A", album: "X", durationMs: 1_000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1)) }
        let id = try XCTUnwrap(lib.tracks.first?.id), before = lib.index.generation
        var runs = 0
        let paced = PacedWork(interval: { 0 }) { done in runs += 1; done() }
        func pass(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        pass(0.1)
        governor.setInBackground(true)
        pass(0.1)
        for n in 1...5 { lib.updateFromPlayback(id) { $0.playCount = n }; lib.updateAll { $0.update(id) { $0.title = "Title \(n)" } }; paced.ask() }
        pass(3.5)
        XCTAssertEqual(lib.index.generation, before); XCTAssertEqual(runs, 0)
        XCTAssertEqual(lib.track(id)?.title, "Title 5", "the change itself is there at once")
        governor.setInBackground(false)
        let end = Date().addingTimeInterval(10)
        while lib.index.tracks[id]?.title != "Title 5" || runs == 0, Date() < end { pass(0.05) }
        XCTAssertEqual(lib.index.tracks[id]?.title, "Title 5"); XCTAssertEqual(lib.index.tracks[id]?.playCount, 5)
        XCTAssertEqual(runs, 1, "five changes are one update")
    }

    func testFavouriteAlbumPersistsAndFollowsARename() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let id = try XCTUnwrap(lib.tracks.first?.id)
        lib.update(id) { $0.artist = "Air"; $0.album = "Moon" }
        let album = try XCTUnwrap(lib.index.album(of: id))
        lib.toggleFavorite(album)
        XCTAssertTrue(lib.isFavorite(album)); XCTAssertFalse(try XCTUnwrap(lib.track(id)).favorite)
        lib.update(id) { $0.album = "Moon Safari" }
        XCTAssertTrue(lib.isFavorite(try XCTUnwrap(lib.index.album(of: id))))
        lib.saveNow()
        XCTAssertEqual(try LibraryModel(directory: dir).favoriteAlbums.map(\.title), ["Moon Safari"])
    }

    func testAddingToAPlaylistSkipsSongsAlreadyInItAndCanBeTakenBack() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac"), fixture("groove.mp3")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let ids = lib.tracks.map(\.id)
        let p = lib.createPlaylist("Road", trackIds: [ids[0]])
        XCTAssertEqual(lib.addNewToPlaylist(p.id, ids), [ids[1]], "the song already there is not added twice")
        lib.addToPlaylist(p.id, ids)
        XCTAssertEqual(lib.playlists.first?.trackIds, ids)
        lib.removeRecentlyAdded(p.id, [ids[1]])
        XCTAssertEqual(lib.playlists.first?.trackIds, [ids[0]])
        lib.settings.playlistLayout = .list
        lib.saveNow()
        XCTAssertEqual(try LibraryModel(directory: dir).settings.playlistLayout, .list, "the layout is remembered")
    }

    func testProfilePictureIsScaledSavedAndRemoved() throws {
        let profile = ProfileStore()
        profile.configure(directory: dir)
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 600)).image { c in UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 1000, height: 600)) }
        XCTAssertTrue(profile.setPhoto(try XCTUnwrap(wide.pngData())))
        XCTAssertEqual(profile.image?.size.width, 512); XCTAssertEqual(profile.image?.size.height, 512)
        let file = dir.appendingPathComponent("Profile/photo.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(profile.setPhoto(Data("not a picture".utf8)), "an unreadable file is refused")
        profile.removePhoto()
        XCTAssertNil(profile.image); XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(ProfileAvatar.initials("Ada Lovelace King"), "AL"); XCTAssertNil(ProfileAvatar.initials("  "))
    }

    func testLoopExportImportRoundTrip() throws {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles([fixture("groove.flac")]) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let t = try XCTUnwrap(lib.tracks.first)
        lib.saveLoop(SavedLoop(trackId: t.id, startFrame: 143_326, endFrame: 496_128, sampleRate: 22_050, crossfadeMs: 25, correlation: 0.9, origin: .manual, trackTitle: t.title, trackArtist: t.artist))
        let url = try lib.exportLoops()
        // a second library with the same file imports the loop by fingerprint
        let other = try LibraryModel(directory: dir.appendingPathComponent("other"))
        let exp2 = expectation(description: "import2")
        other.importFiles([fixture("groove.flac")]) { _ in exp2.fulfill() }
        wait(for: [exp2], timeout: 30)
        let plan = try other.importPlan(url, replaceManual: false)
        XCTAssertEqual(plan.count(.apply), 1)
        XCTAssertEqual(other.applyImport(plan), 1)
        XCTAssertEqual(other.loops.first?.startFrame, 143_326)
    }
}
