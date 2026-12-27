import Foundation

/// Where a song's information comes from, in this order: what the user typed, the file, the catalogue
/// entry the song was matched to, then other sources. A lower one only fills what is missing.
extension Track {
    /// `provenance` of a field the user edited.
    public static let manual = "You"

    public var allGenres: [String] { Genres.split(Genres.join([genre].compactMap { $0 } + moreGenres)) }
    public mutating func setGenres(_ g: [String]) { genre = g.first; moreGenres = Array(g.dropFirst()) }

    /// The user changed (or emptied) this field themselves.
    public func editedByUser(_ f: TagField) -> Bool {
        if provenance[f.rawValue] == Track.manual || libraryOnlyFields.contains(f.rawValue) { return true }
        guard let o = originalTags, provenance[f.rawValue] == nil else { return false }
        return tagSnapshot.edits(from: o).keys.contains(f)
    }

    /// Everything the file says, for a song that is being imported.
    public mutating func take(_ t: TrackTags) {
        setGenres(t.genres); composer = t.composer; dates = t.dates
        trackTotal = t.trackTotal; discTotal = t.discTotal
        tagReader = TagRefresh.version
    }

    /// Adds what the file says where the library has nothing, for songs imported by an older version, which did
    /// not read these fields. Nothing the library already has is changed. Returns whether anything was added.
    @discardableResult public mutating func fill(from t: TrackTags) -> Bool {
        let before = self
        func open(_ f: TagField) -> Bool { !editedByUser(f) }
        if albumArtist == nil, open(.albumArtist) { albumArtist = t.albumArtist }
        if artist == nil, open(.artist) { artist = t.artist }
        if album == nil, open(.album) { album = t.album }
        if composer == nil, open(.composer) { composer = t.composer }
        if trackNumber == nil, open(.track) { trackNumber = t.trackNumber }
        if discNumber == nil, open(.disc) { discNumber = t.discNumber }
        if year == nil, open(.year) { year = t.year }
        // more of the same: "Rock" becomes "Rock; Pop" when the file says so, another genre stays as it is
        if open(.genre), !t.genres.isEmpty, provenance["genre"] == nil || TextKey.genre(genre) == nil,
           TextKey.genre(genre) == nil || (moreGenres.isEmpty && Genres.split(genre).first?.lowercased() == t.genres[0].lowercased()) { setGenres(t.genres) }
        trackTotal = trackTotal ?? t.trackTotal; discTotal = discTotal ?? t.discTotal
        if dates.original == nil, provenance["originalDate"] == nil { dates.original = t.dates.original }
        dates.release = dates.release ?? t.dates.release; dates.recorded = dates.recorded ?? t.dates.recorded; dates.reissue = dates.reissue ?? t.dates.reissue
        // values that come from the file are not the user's edits: Revert keeps them
        if var o = originalTags {
            if before.artist == nil { o.artist = o.artist ?? artist }
            if before.album == nil { o.album = o.album ?? album }
            if before.albumArtist == nil { o.albumArtist = o.albumArtist ?? albumArtist }
            if before.composer == nil { o.composer = o.composer ?? composer }
            if before.trackNumber == nil { o.trackNumber = o.trackNumber ?? trackNumber }
            if before.discNumber == nil { o.discNumber = o.discNumber ?? discNumber }
            if before.year == nil { o.year = o.year ?? year }
            if before.tagSnapshot.genre != tagSnapshot.genre { o.genre = tagSnapshot.genre }
            originalTags = o
        }
        let changed = self != before
        tagReader = TagRefresh.version
        return changed
    }

    /// Adds what the catalogue's entry of this very song says where neither the user nor the file has anything.
    /// The catalogue's date is the release of its edition and is never taken for the original date.
    @discardableResult public mutating func fill(from i: CatalogueItem) -> Bool {
        let before = self, source = Track.catalogueName
        if TextKey.genre(genre) == nil, !editedByUser(.genre), let g = i.genre, TextKey.genre(g) != nil { setGenres([g]); provenance["genre"] = source }
        let sameAlbum = album.map { NewMusic.base($0) == NewMusic.base(i.album ?? "") } ?? false
        if sameAlbum {
            if trackNumber == nil, !editedByUser(.track), let n = i.trackNumber { trackNumber = n; provenance["track"] = source }
            if discNumber == nil, !editedByUser(.disc), let n = i.discNumber { discNumber = n; provenance["disc"] = source }
            if dates.release == nil, year == nil, !editedByUser(.year), let d = SongDates.normalize(i.releaseDate) {
                dates.release = d; year = SongDates.year(d); provenance["releaseDate"] = source; provenance["year"] = source
            }
        }
        return self != before
    }

    /// The user's own original date ("" removes it).
    public mutating func setOriginalDate(_ s: String) { dates.original = SongDates.normalize(s); provenance["originalDate"] = Track.manual }
}

/// Songs whose file has not been read by the current tag reader yet.
public enum TagRefresh {
    /// 1: track and disc numbers, album artist, composer, every genre and the original date of all formats.
    public static let version = 1
    public static func pending(_ tracks: [Track]) -> [UUID] { tracks.filter { $0.tagReader < version }.map(\.id) }

    /// The tags of any supported file but Ogg, whose reader needs the decoder.
    public static func read(_ url: URL) -> TrackTags? { FlacTags.read(url: url)?.0 ?? FileTags.read(url: url) }
}
