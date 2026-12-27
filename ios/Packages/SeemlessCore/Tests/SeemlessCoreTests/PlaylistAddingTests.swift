import XCTest
@testable import SeemlessCore

final class PlaylistAddingTests: XCTestCase {
    private func track(_ title: String, artist: String, album: String, disc: Int? = nil, number: Int?, year: Int? = nil) -> Track {
        var t = Track(fileName: title, title: title, artist: artist, album: album, genre: nil, durationMs: 1000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        t.trackNumber = number; t.discNumber = disc; t.year = year
        return t
    }
    private func store() throws -> LibraryStore {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return try LibraryStore(directory: d)
    }

    func testOnlyNewSongsAreAddedOnceInOrder() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(PlaylistAdding.newTracks([b, a, b, c], existing: [a]), [b, c])
        XCTAssertTrue(PlaylistAdding.allPresent([a, b], in: [b, c, a]))
        XCTAssertFalse(PlaylistAdding.allPresent([], in: [a]))
        // undoing an add leaves the earlier copy of a song where it was
        XCTAssertEqual(PlaylistAdding.removingLast([a, c], from: [a, b, a, c]), [a, b])
    }

    func testAnAlbumAndAnArtistComeInLibraryOrderWithoutDuplicates() throws {
        let s = try store()
        let old = [track("Two", artist: "Band", album: "First", number: 2, year: 2001), track("One", artist: "Band", album: "First", number: 1, year: 2001)]
        let new = [track("B-side", artist: "Band", album: "Second", disc: 2, number: 1, year: 2010), track("Opener", artist: "Band", album: "Second", disc: 1, number: 1, year: 2010)]
        let index = LibraryIndex(tracks: old + new)
        let first = try XCTUnwrap(index.albums.values.first { $0.title == "First" })
        let p = s.createPlaylist("Mix", trackIds: [old[0].id])
        // the album: "One" is added before "Two", and "Two" (already there) is not added again
        XCTAssertEqual(s.addNewToPlaylist(p.id, first.trackIds), [old[1].id])
        let artist = try XCTUnwrap(index.artists.values.first { $0.name == "Band" })
        // the artist: newest album first, disc 1 before disc 2; nothing already there twice
        XCTAssertEqual(s.addNewToPlaylist(p.id, artist.trackIds), [new[1].id, new[0].id])
        XCTAssertEqual(s.playlists[0].trackIds, [old[0].id, old[1].id, new[1].id, new[0].id])
        XCTAssertEqual(s.addNewToPlaylist(p.id, artist.trackIds), [])
        s.removeRecentlyAdded(p.id, [new[1].id, new[0].id])
        XCTAssertEqual(s.playlists[0].trackIds, [old[0].id, old[1].id])
    }

    func testLayoutIsRememberedAndOldSettingsOpenAsAGrid() throws {
        var set = PlayerSettings()
        XCTAssertEqual(set.playlistLayout, .grid); XCTAssertEqual(set.playlistKind, .playlists)
        set.playlistLayout = .list; set.playlistKind = .smart
        let back = try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(set))
        XCTAssertEqual(back.playlistLayout, .list); XCTAssertEqual(back.playlistKind, .smart)
        let old = try JSONDecoder().decode(PlayerSettings.self, from: Data(#"{"gapless":false}"#.utf8))
        XCTAssertEqual(old.playlistLayout, .grid); XCTAssertFalse(old.gapless)
    }
}
