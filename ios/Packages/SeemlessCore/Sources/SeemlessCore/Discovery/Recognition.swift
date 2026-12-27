import Foundation

/// What ShazamKit reported for a match (the app copies these fields from `SHMatchedMediaItem`).
public struct RecognizedMedia: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String?
    public var genres: [String]
    public var isrc: String?
    public var appleMusicID: String?
    public var appleMusicURL: String?
    public var artworkURL: String?
    public var releaseDate: Date?
    public var explicit: Bool?
    /// ShazamKit's match offset and frequency skew, when exposed (no confidence score is published).
    public var matchOffset: Double?
    public var frequencySkew: Double?
    public init(title: String, artist: String, album: String? = nil, genres: [String] = [], isrc: String? = nil, appleMusicID: String? = nil,
                appleMusicURL: String? = nil, artworkURL: String? = nil, releaseDate: Date? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.genres = genres; self.isrc = isrc; self.appleMusicID = appleMusicID
        self.appleMusicURL = appleMusicURL; self.artworkURL = artworkURL; self.releaseDate = releaseDate
    }
}

/// A recognised song kept in the Recognition history (stored in the library, included in backups).
public struct RecognitionRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var recognizedAt: Date
    public var media: RecognizedMedia
    /// The song in the library it was linked to, if any (never a new, unplayable entry).
    public var linkedTrackId: UUID?
    public init(id: UUID = UUID(), recognizedAt: Date = Date(), media: RecognizedMedia, linkedTrackId: UUID? = nil) {
        self.id = id; self.recognizedAt = Date(timeIntervalSince1970: recognizedAt.timeIntervalSince1970.rounded(.down)); self.media = media; self.linkedTrackId = linkedTrackId
    }
}

/// One field's candidate values from the different sources.
public struct FieldCandidates: Equatable, Sendable {
    public var field: TagField
    public var values: [(value: String, source: String)]
    public var chosen: (value: String, source: String)?
    public var conflict: Bool { Set(values.map { TextKey.fold($0.value) }).count > 1 }
    public static func == (a: FieldCandidates, b: FieldCandidates) -> Bool {
        a.field == b.field && a.values.map(\.value) == b.values.map(\.value) && a.values.map(\.source) == b.values.map(\.source)
            && a.chosen?.value == b.chosen?.value && a.chosen?.source == b.chosen?.source
    }
}

/// Information about a recording from several sources, reconciled field by field.
///
/// Shazam establishes which recording it is (title, artist, ISRC). MusicBrainz — looked up by ISRC when
/// there is one, otherwise searched — supplies release, date and identifiers. The iTunes catalog fills
/// gaps (genre, track number). For each field the value with the most agreement wins; ties go to the
/// source order Shazam > MusicBrainz > iTunes for title/artist and MusicBrainz > Shazam > iTunes for
/// album/date. Disagreements are kept so the user can choose, and every value records its source.
public struct ReconciledMetadata: Equatable, Sendable {
    public var fields: [FieldCandidates]
    public var musicBrainzRecordingId: String?
    public var musicBrainzArtistId: String?
    /// The automatic match is uncertain (no ISRC match and a weak search score, or several recordings).
    public var uncertain: Bool
    public var candidates: [MBRecording]
    /// The catalogue entry these values were compared with, when the Metadata Fetcher supplied one.
    public var catalogue: CatalogueItem?

    public init(fields: [FieldCandidates], musicBrainzRecordingId: String?, musicBrainzArtistId: String?, uncertain: Bool,
                candidates: [MBRecording], catalogue: CatalogueItem? = nil) {
        self.fields = fields; self.musicBrainzRecordingId = musicBrainzRecordingId; self.musicBrainzArtistId = musicBrainzArtistId
        self.uncertain = uncertain; self.candidates = candidates; self.catalogue = catalogue
    }

    public func value(_ f: TagField) -> String? { fields.first { $0.field == f }?.chosen?.value }
    public func source(_ f: TagField) -> String? { fields.first { $0.field == f }?.chosen?.source }
    public var conflicts: [TagField] { fields.filter(\.conflict).map(\.field) }

    public static func reconcile(shazam: RecognizedMedia?, musicBrainz: [MBRecording], matchedByISRC: Bool, iTunes: [ITunesTrack],
                                 catalogue: CatalogueItem? = nil) -> ReconciledMetadata {
        let refTitle = shazam?.title ?? catalogue?.name ?? musicBrainz.first?.title ?? iTunes.first?.title ?? ""
        let refArtist = shazam?.artist ?? catalogue?.artist ?? musicBrainz.first?.artistCredit ?? iTunes.first?.artist ?? ""
        func same(_ a: String, _ b: String) -> Bool { TextKey.title(a) == TextKey.title(b) }
        func sameArtist(_ a: String, _ b: String) -> Bool { PrimaryArtist.sameLead(a, b) }
        // keep only candidates that are the same song as the reference
        let mb = musicBrainz.filter { matchedByISRC || (same($0.title, refTitle) && sameArtist($0.artistCredit, refArtist)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : ($0.bestRelease?.date ?? "9999") < ($1.bestRelease?.date ?? "9999") }
        let it = iTunes.filter { same($0.title, refTitle) && sameArtist($0.artist, refArtist) }
        let rec = mb.first, rel = rec?.bestRelease, itBest = it.first

        // an entry the user picked is used as it is, whatever it is called
        let cat = catalogue
        let mf = MetadataFetcherClient.sourceName
        var out: [FieldCandidates] = []
        func add(_ f: TagField, _ vals: [(String?, String)], preferring order: [String]) {
            let v = vals.compactMap { pair -> (value: String, source: String)? in
                guard let s = pair.0?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
                return (s, pair.1)
            }
            guard !v.isEmpty else { return }
            // most agreement, then source preference
            let groups = Dictionary(grouping: v, by: { TextKey.fold($0.value) })
            let best = groups.values.max { a, b in
                if a.count != b.count { return a.count < b.count }
                let ra = a.map { order.firstIndex(of: $0.source) ?? 99 }.min()!, rb = b.map { order.firstIndex(of: $0.source) ?? 99 }.min()!
                return ra > rb
            }!
            let chosen = best.min { (order.firstIndex(of: $0.source) ?? 99) < (order.firstIndex(of: $1.source) ?? 99) }!
            out.append(FieldCandidates(field: f, values: v, chosen: chosen))
        }
        let year: (Date?) -> String? = { d in d.map { String(Calendar(identifier: .gregorian).component(.year, from: $0)) } }
        add(.title, [(shazam?.title, "Shazam"), (rec?.title, "MusicBrainz"), (cat?.name, mf), (itBest?.title, "Apple iTunes")], preferring: ["Shazam", mf, "MusicBrainz", "Apple iTunes"])
        add(.artist, [(shazam?.artist, "Shazam"), (rec?.artistCredit, "MusicBrainz"), (cat?.artist, mf), (itBest?.artist, "Apple iTunes")], preferring: ["Shazam", mf, "MusicBrainz", "Apple iTunes"])
        add(.album, [(rel?.title, "MusicBrainz"), (shazam?.album, "Shazam"), (cat?.album, mf), (itBest?.album, "Apple iTunes")], preferring: [mf, "MusicBrainz", "Shazam", "Apple iTunes"])
        add(.albumArtist, [(cat?.albumArtist, mf)], preferring: [mf])
        add(.year, [(rel?.year.map(String.init), "MusicBrainz"), (year(shazam?.releaseDate), "Shazam"), (cat?.year.map(String.init), mf), (itBest?.year.map(String.init), "Apple iTunes")],
            preferring: [mf, "MusicBrainz", "Shazam", "Apple iTunes"])
        add(.genre, [(shazam?.genres.first, "Shazam"), (rec?.genres.first.map { $0.capitalized }, "MusicBrainz"), (cat?.genre, mf), (itBest?.genre, "Apple iTunes")],
            preferring: ["Shazam", mf, "Apple iTunes", "MusicBrainz"])
        add(.track, [(cat?.trackNumber.map(String.init), mf), (itBest?.trackNumber.map(String.init), "Apple iTunes")], preferring: [mf, "Apple iTunes"])
        add(.disc, [(cat?.discNumber.map(String.init), mf), (itBest?.discNumber.map(String.init), "Apple iTunes")], preferring: [mf, "Apple iTunes"])

        let closeSecond = mb.count > 1 && !matchedByISRC && (mb[0].score - mb[1].score) < 5 && mb[0].bestRelease?.title != mb[1].bestRelease?.title
        let uncertain = cat == nil && !matchedByISRC && ((rec?.score ?? 0) < 90 || closeSecond)
        return ReconciledMetadata(fields: out, musicBrainzRecordingId: rec?.id, musicBrainzArtistId: rec?.primaryArtistId, uncertain: uncertain, candidates: mb, catalogue: cat)
    }
}

/// Which of the library's songs a recognised recording could be (to avoid duplicates and to link it).
public enum RecognitionMatcher {
    public static func localMatches(title: String, artist: String, in tracks: [Track]) -> [Track] {
        let r = PrimaryArtist(tracks: tracks)
        let tk = TextKey.title(title), ak = PrimaryArtist.key(r.resolve(artist) ?? artist)
        return tracks.filter { t in
            TextKey.title(t.title) == tk && [t.artist, t.albumArtist].compactMap { $0 }.contains { PrimaryArtist.key(r.resolve($0) ?? $0) == ak || PrimaryArtist.key($0) == PrimaryArtist.key(artist) }
        }
    }
}

/// Applying enriched information to a song: fields the user edited by hand are never overwritten
/// silently — they are only proposed, unticked. Returns the snapshot to save and the provenance to record.
public enum MetadataApplication {
    public struct Proposal: Equatable, Sendable {
        public var field: TagField
        public var current: String?
        public var proposed: String
        public var source: String
        /// Ticked by default (the field is empty, or differs and was never edited by the user).
        public var selected: Bool
        public var editedByUser: Bool
        /// Every different value the sources gave, the proposed one first (one entry when they agree).
        public var alternatives: [Alternative] = []

        public struct Alternative: Equatable, Hashable, Sendable {
            public var value: String
            public var source: String
        }
        /// The user picks another source's value.
        public mutating func choose(_ a: Alternative) { proposed = a.value; source = a.source; selected = true }
    }

    public static func proposals(for t: Track, from m: ReconciledMetadata) -> [Proposal] {
        let snap = t.tagSnapshot
        func current(_ f: TagField) -> String? {
            switch f {
            case .title: return snap.title; case .artist: return snap.artist; case .album: return snap.album; case .albumArtist: return snap.albumArtist
            case .genre: return snap.genre; case .year: return snap.year.map(String.init); case .track: return snap.trackNumber.map(String.init)
            case .disc: return snap.discNumber.map(String.init); case .composer: return snap.composer
            }
        }
        func edited(_ f: TagField) -> Bool {
            if t.libraryOnlyFields.contains(f.rawValue) { return true }
            guard let o = t.originalTags else { return false }
            return snap.edits(from: o).keys.contains(f)
        }
        return m.fields.compactMap { fc in
            guard let c = fc.chosen else { return nil }
            let cur = current(fc.field)
            var seen: Set<String> = [TextKey.fold(c.value)]
            var alternatives = [Proposal.Alternative(value: c.value, source: c.source)]
            for v in fc.values where seen.insert(TextKey.fold(v.value)).inserted { alternatives.append(Proposal.Alternative(value: v.value, source: v.source)) }
            if let cur, TextKey.fold(cur) == TextKey.fold(c.value) { return nil }
            let ed = edited(fc.field)
            return Proposal(field: fc.field, current: cur, proposed: c.value, source: c.source, selected: !ed && (cur == nil || fc.field != .title), editedByUser: ed, alternatives: alternatives)
        }
    }

    /// The new tag snapshot with the selected proposals applied.
    public static func apply(_ ps: [Proposal], to t: Track) -> (TagSnapshot, [String: String]) {
        var s = t.tagSnapshot, prov: [String: String] = [:]
        for p in ps where p.selected {
            switch p.field {
            case .title: s.title = p.proposed; case .artist: s.artist = p.proposed; case .album: s.album = p.proposed
            case .albumArtist: s.albumArtist = p.proposed; case .genre: s.genre = p.proposed; case .year: s.year = Int(p.proposed)
            case .track: s.trackNumber = Int(p.proposed); case .disc: s.discNumber = Int(p.proposed); case .composer: s.composer = p.proposed
            }
            prov[p.field.rawValue] = p.source
        }
        return (s, prov)
    }
}
