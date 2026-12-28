import Foundation
import SeemlessCore

/// Writes readable copies of library data into Seemless's folder in Files. These are exports for use
/// elsewhere; a full backup (Backups folder) is what restores Seemless.
enum FilesExporter {
    enum Kind: String, CaseIterable, Identifiable {
        case savedLoops, playlists, metadata, lyrics, artwork
        var id: String { rawValue }
        var title: String {
            switch self {
            case .savedLoops: return "Saved Loops"; case .playlists: return "Playlists (M3U)"; case .metadata: return "Song Information (JSON)"
            case .lyrics: return "Lyrics (.lrc / .txt)"; case .artwork: return "Album Artwork"
            }
        }
        var folder: String {
            switch self {
            case .savedLoops: return "SavedLoops"; case .playlists: return "Playlists"; case .metadata: return "Metadata"
            case .lyrics: return "Lyrics"; case .artwork: return "Artwork"
            }
        }
    }

    /// Returns how many files were written.
    static func export(_ kind: Kind, library: LibraryModel) throws -> Int {
        FilesLocations.ensureFolders()
        let dir = FilesLocations.folder(kind.folder)
        let fm = FileManager.default
        switch kind {
        case .savedLoops:
            let tmp = try library.exportLoops()
            let dest = dir.appendingPathComponent(tmp.lastPathComponent)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: tmp, to: dest)
            return 1
        case .playlists:
            var n = 0
            for p in library.playlists {
                try SongList.write(library.tracks(of: p), name: p.name, as: .m3u8).write(to: dir.appendingPathComponent(safe(p.name) + ".m3u8"), options: .atomic)
                n += 1
            }
            return n
        case .metadata:
            struct Row: Encodable {
                let title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, year: Int?, track: Int?, disc: Int?
                let composer: String?, durationMs: Int64, format: String, favorite: Bool, rating: Int, playCount: Int, editedInLibraryOnly: [String]
                let genres: [String], trackTotal: Int?, discTotal: Int?, originalReleaseDate: String?, releaseDate: String?, recordingDate: String?, reissueDate: String?, sources: [String: String]
            }
            let rows = library.tracks.map { t in
                Row(title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre, year: t.year, track: t.trackNumber,
                    disc: t.discNumber, composer: t.composer, durationMs: t.durationMs, format: t.format, favorite: t.favorite, rating: t.rating,
                    playCount: t.playCount, editedInLibraryOnly: t.libraryOnlyFields,
                    genres: t.allGenres, trackTotal: t.trackTotal, discTotal: t.discTotal, originalReleaseDate: t.dates.original, releaseDate: t.dates.release,
                    recordingDate: t.dates.recorded, reissueDate: t.dates.reissue, sources: t.provenance)
            }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(rows).write(to: dir.appendingPathComponent("Seemless Songs \(FilesLocations.stamp()).json"), options: .atomic)
            return 1
        case .lyrics:
            var n = 0
            for t in library.tracks {
                guard let text = t.userLyrics ?? t.lyrics, !text.isEmpty else { continue }
                let ext = LrcParser.looksLikeLrc(text) ? "lrc" : "txt"
                try text.write(to: dir.appendingPathComponent(safe("\(t.displayArtist) - \(t.title)") + "." + ext), atomically: true, encoding: .utf8)
                n += 1
            }
            return n
        case .artwork:
            var n = 0
            for a in library.index.albums.values {
                guard let id = a.artworkTrackId, let data = try? Data(contentsOf: library.store.artworkURL(for: id)) else { continue }
                let ext = LibraryModel.mime(data) == "image/png" ? "png" : "jpg"
                try data.write(to: dir.appendingPathComponent(safe("\(a.artist) - \(a.title)") + "." + ext), options: .atomic)
                n += 1
            }
            return n
        }
    }

    /// The song list of one playlist, ready for the share sheet.
    static func songList(_ p: Playlist, as format: SongList.Format, library: LibraryModel) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(safe(p.name) + "." + format.rawValue)
        try SongList.write(library.tracks(of: p), name: p.name, as: format).write(to: u, options: .atomic)
        return u
    }

    /// File-name-safe text (letters of any language, digits, spaces, . _ -).
    static func safe(_ s: String) -> String {
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: " ._-"))
        let cleaned = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " })
        let collapsed = cleaned.split(separator: " ").joined(separator: " ")
        return String((collapsed.isEmpty ? "Untitled" : collapsed).prefix(120))
    }
}
