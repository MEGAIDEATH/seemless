import Foundation
import SeemlessCore

/// Editing song and album information.
///
/// Where Seemless can rewrite the file (FLAC and MP3 in its own storage), the tags — and artwork, if
/// changed — are written into a copy, the copy is checked to carry byte-identical audio, and only then
/// does it replace the file. Otherwise (other formats, songs played in place from a folder, or a
/// failed check) the change is kept in Seemless's library and the song is marked as edited "in the
/// library only". The two cases are reported separately, never as one.
extension LibraryModel {
    enum TagEditOutcome: Equatable {
        case writtenToFile
        case savedInLibraryOnly(reason: String)
        case nothingChanged
    }

    struct ArtworkEdit { let data: Data }

    /// Why a song's file cannot be rewritten, or nil if it can.
    func fileWriteBlocker(_ t: Track) -> String? {
        if t.isFromFolder { return "This song is played from one of your music folders; Seemless does not change files it does not own. The change is kept in Seemless's library." }
        let url = fileURL(t)
        if !FileManager.default.fileExists(atPath: url.path) { return "The song's file is missing. The change is kept in Seemless's library." }
        if !TagWriter.canWrite(url) { return "\(t.format) files are not rewritten on iOS: the change is kept in Seemless's library and used everywhere in the app." }
        return nil
    }

    func editTags(_ id: UUID, to new: TagSnapshot, artwork: ArtworkEdit? = nil, lyrics: String?? = nil) throws -> TagEditOutcome {
        guard let t = track(id) else { throw NetworkError("The song is no longer in the library.") }
        let old = t.tagSnapshot
        let edits = new.edits(from: old)
        let lyricsChanged: Bool = { if case .some(let l) = lyrics { return l != t.userLyrics } else { return false } }()
        if edits.isEmpty && artwork == nil && !lyricsChanged { return .nothingChanged }

        var outcome: TagEditOutcome = .writtenToFile
        if !edits.isEmpty || artwork != nil {
            if let blocker = fileWriteBlocker(t) {
                outcome = .savedInLibraryOnly(reason: blocker)
            } else {
                do { try Self.rewrite(fileURL(t), edits: edits, artwork: artwork) }
                catch { outcome = .savedInLibraryOnly(reason: "The file could not be rewritten (\(error.localizedDescription)); it is unchanged and the edit is kept in Seemless's library.") }
            }
        } else {
            outcome = .savedInLibraryOnly(reason: "Lyrics are kept in Seemless's library.")
        }

        if let artwork {
            try artwork.data.write(to: store.artworkURL(for: id), options: .atomic)
        }
        let url = fileURL(t)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        let fields = Set(edits.keys.map(\.rawValue) + (artwork != nil ? ["artwork"] : []))
        update(id) { tr in
            if !edits.isEmpty || artwork != nil, tr.originalTags == nil { tr.originalTags = old }
            tr.apply(new)
            for f in edits.keys { tr.provenance[f.rawValue] = Track.manual }
            if artwork != nil { tr.hasArtwork = true; tr.artworkEdited = true }
            if case .some(let l) = lyrics {
                let text = l?.trimmingCharacters(in: .whitespacesAndNewlines)
                tr.userLyrics = (text?.isEmpty ?? true) ? nil : text
                tr.userLyricsSource = tr.userLyrics == nil ? nil : (LrcParser.looksLikeLrc(tr.userLyrics!) ? .externalLrc : .externalTxt)
            }
            switch outcome {
            case .writtenToFile:
                tr.tagsWrittenToFile = true
                tr.libraryOnlyFields.removeAll { fields.contains($0) }
                if let size { tr.fileSize = size }
            case .savedInLibraryOnly:
                tr.libraryOnlyFields = Array(Set(tr.libraryOnlyFields).union(fields)).sorted()
            case .nothingChanged: break
            }
        }
        if artwork != nil { artworkChanged(id) }
        // the analysis is bound to the file size; a rewritten file keeps its audio, so keep the result valid
        if case .writtenToFile = outcome, let size, var a = analysis(for: id) { a.fileSize = size; setAnalysis(a) }
        return outcome
    }

    /// Writes a copy, checks its audio is byte-identical to the original, then swaps it in (keeping the
    /// original as a backup until the swap succeeded).
    static func rewrite(_ url: URL, edits: [TagField: String?], artwork: ArtworkEdit?) throws {
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tagging")
        let backup = dir.appendingPathComponent(".\(url.lastPathComponent).backup")
        let fm = FileManager.default
        try? fm.removeItem(at: tmp)
        let picture = artwork.map { EmbeddedPicture(mimeType: Self.mime($0.data), data: $0.data) }
        try TagWriter.write(url, to: tmp, edits: edits, picture: picture)
        guard TagWriter.sameAudio(url, tmp) else {
            try? fm.removeItem(at: tmp)
            throw NetworkError("the rewritten copy did not carry identical audio")
        }
        try? fm.removeItem(at: backup)
        try fm.moveItem(at: url, to: backup)
        do { try fm.moveItem(at: tmp, to: url) } catch { try? fm.moveItem(at: backup, to: url); throw error }
        try? fm.removeItem(at: backup)
    }

    static func mime(_ d: Data) -> String {
        let b = [UInt8](d.prefix(4))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        return "image/jpeg"
    }

    func revertTags(_ id: UUID) throws -> TagEditOutcome? {
        guard let orig = track(id)?.originalTags else { return nil }
        let r = try editTags(id, to: orig)
        update(id) { t in
            t.originalTags = nil; t.libraryOnlyFields.removeAll { $0 != "artwork" }
            for f in TagField.allCases where t.provenance[f.rawValue] == Track.manual { t.provenance[f.rawValue] = nil }
        }
        return r
    }

    /// Album-level edit: only the fields the user changed are applied, to every song of the album;
    /// per-song titles, numbers and artists are kept. Returns how many songs were written to their
    /// files and how many kept the change in the library only.
    func editAlbum(_ albumId: AlbumID, changes: AlbumChanges, artwork: ArtworkEdit?) -> (written: Int, libraryOnly: Int, failures: [String]) {
        guard let album = index.albums[albumId] else { return (0, 0, ["The album is no longer in the library."]) }
        var written = 0, libOnly = 0, failures: [String] = []
        for id in album.trackIds {
            guard let t = track(id) else { continue }
            var snap = t.tagSnapshot
            if let v = changes.album { snap.album = v }
            if let v = changes.albumArtist { snap.albumArtist = v }
            if let v = changes.genre { snap.genre = v }
            if let v = changes.year { snap.year = v }
            if let v = changes.composer { snap.composer = v }
            do {
                switch try editTags(id, to: snap, artwork: artwork) {
                case .writtenToFile: written += 1
                case .savedInLibraryOnly: libOnly += 1
                case .nothingChanged: break
                }
            } catch { failures.append("\(t.title): \(error.localizedDescription)") }
        }
        return (written, libOnly, failures)
    }

    /// nil = leave as it is; .some(nil) = clear.
    struct AlbumChanges {
        var album: String??
        var albumArtist: String??
        var genre: String??
        var year: Int??
        var composer: String??
        var isEmpty: Bool { album == nil && albumArtist == nil && genre == nil && year == nil && composer == nil }
    }
}
