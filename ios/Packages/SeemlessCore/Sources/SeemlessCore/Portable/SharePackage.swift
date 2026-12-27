import Foundation

/// Everything that can be sent from one Seemless to another, in one format ("seemless-share", version 1):
/// a song, an album, an artist, a playlist, a Replay, a listening recap or the all-time statistics.
///
/// A package is a ZIP with the extension `.seemless` holding `share.json`, pictures under `artwork/`, a
/// `README.txt`, and, only when the user chose to include them, the audio files under `audio/`. Without
/// audio it is information only: the receiving iPhone matches each song against its own library
/// (fingerprint, then file size and length, then tags) and lists the songs it does not have. With audio,
/// songs it does not have can be added: always as new files, never over an existing one. Fields added
/// later are optional; `version` only goes up when an older Seemless could misread a package. Playlist
/// files made by Seemless 1.2.x (`.seemlessplaylist`) are still read. Documented in DATA_BACKUP_FORMAT.md.
public enum SharePackage {
    public static let format = "seemless-share"
    public static let version = 1
    public static let fileExtension = "seemless"
    public static let playlistFileExtension = "seemlessplaylist"
    public static let manifestName = "share.json"

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case song, album, artist, playlist, replay, recap, statistics
        public var label: String {
            switch self {
            case .song: return "Song"; case .album: return "Album"; case .artist: return "Artist"; case .playlist: return "Playlist"
            case .replay: return "Replay"; case .recap: return "Listening Recap"; case .statistics: return "All-time Statistics"
            }
        }
        /// Kinds made of songs, whose audio can be included.
        public var holdsSongs: Bool { self == .song || self == .album || self == .playlist || self == .replay }
    }

    /// An artist's page. No audio and no songs: only references to releases.
    public struct Artist: Codable, Equatable, Sendable {
        public var profile: ArtistProfile
        public init(_ p: ArtistProfile) { profile = p }
    }

    /// Someone's listening figures. Shown by the receiving iPhone, never added to its own history.
    public struct Figures: Codable, Equatable, Sendable {
        public struct Number: Codable, Equatable, Sendable {
            public var label: String, value: String
            public init(_ label: String, _ value: String) { self.label = label; self.value = value }
        }
        public struct Ranked: Codable, Equatable, Sendable {
            public var name: String, detail: String?, plays: Int, minutes: Int
            /// The entry name of its picture in the package.
            public var artwork: String?
            public init(name: String, detail: String? = nil, plays: Int, minutes: Int, artwork: String? = nil) {
                self.name = name; self.detail = detail; self.plays = plays; self.minutes = minutes; self.artwork = artwork
            }
        }
        /// "2026", "2026-03", or "all" for all time.
        public var period: String
        public var minutes: Int
        public var numbers: [Number] = []
        public var topSongs: [Ranked] = [], topArtists: [Ranked] = [], topAlbums: [Ranked] = []
        public var milestones: [Number] = []
        public var records: [Number] = []
        public init(period: String, minutes: Int) { self.period = period; self.minutes = minutes }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var position: Int
        public var title: String
        public var artist: String?
        public var album: String?
        public var albumArtist: String?
        public var trackNumber: Int?
        public var discNumber: Int?
        public var year: Int?
        public var genre: String?
        public var durationMs: Int64
        public var format: String?
        public var fileSize: Int64?
        /// `FileIdentity.quickHash` of the audio file: the same file on another iPhone has the same one.
        public var contentHash: String?
        public var catalogueTrackId: Int?
        public var catalogueAlbumId: Int?
        public var appleMusicURL: String?
        /// The entry name of the song's artwork in the package.
        public var artwork: String?
        /// The entry name of the song's audio file in the package (only in packages with audio).
        public var audio: String?
        public var composer: String?
        /// Every genre; `genre` is the first.
        public var genres: [String]?
        public var dates: SongDates?
        public var trackTotal: Int?
        public var discTotal: Int?
        /// Where fields came from (field name → source; "You" = typed by the sender).
        public var provenance: [String: String]?
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public var format = SharePackage.format
        public var version = SharePackage.version
        public var exportedAt = Date()
        public var appVersion = ""
        public var kind: Kind
        public var includesAudio = false
        public var title: String
        /// An album's artist, a recap's period…
        public var subtitle: String?
        /// A playlist's description.
        public var details: String?
        public var releaseDate: String?
        public var createdAt: Date?
        /// The entry name of the picture that stands for the whole package.
        public var cover: String?
        /// The cover is a picture the sender chose (a playlist's own artwork), not a song's.
        public var customCover: Bool?
        /// In order.
        public var tracks: [Entry] = []
        public var artist: Artist?
        public var figures: Figures?
        public init(kind: Kind, title: String) { self.kind = kind; self.title = title }
    }

    /// The manifest of a 1.2.x playlist file.
    struct PlaylistManifest: Codable {
        struct Info: Codable { var name: String; var description: String?; var createdAt: Date?; var cover: String? }
        static let format = "seemless-playlist", manifestName = "playlist.json"
        var format: String, version: Int, exportedAt: Date, appVersion: String, includesAudio: Bool, playlist: Info, tracks: [Entry]
        var manifest: Manifest {
            var m = Manifest(kind: .playlist, title: playlist.name)
            m.exportedAt = exportedAt; m.appVersion = appVersion; m.includesAudio = includesAudio
            m.details = playlist.description; m.createdAt = playlist.createdAt; m.cover = playlist.cover; m.tracks = tracks
            return m
        }
    }

    /// One song to export: the track, its audio file (nil when its music is not on this iPhone) and its artwork file.
    public struct Source {
        public var track: Track
        public var audio: URL?
        public var artwork: URL?
        public init(track: Track, audio: URL?, artwork: URL?) { self.track = track; self.audio = audio; self.artwork = artwork }
    }

    public struct Cancelled: Error {}

    // MARK: export

    /// Bytes the package will take (audio only when included; artwork counted once per album).
    public static func estimatedSize(_ sources: [Source], includeAudio: Bool) -> Int64 {
        var seen = Set<String>(), total: Int64 = 16_384
        for s in sources {
            if includeAudio, s.audio != nil { total += s.track.fileSize }
            if let a = s.artwork, seen.insert(albumKey(s.track)).inserted { total += fileSize(a) }
        }
        return total
    }

    static func fileSize(_ u: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size]) as? NSNumber)?.int64Value ?? 0 }
    static func albumKey(_ t: Track) -> String { TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString }

    /// Writes the package to `url` (replacing nothing: `url` must not exist yet). `manifest` says what it is;
    /// its songs come from `sources`, in order. `cover` is a picture of its own (a playlist's artwork, an
    /// artist's photo); without one the first song's artwork is the cover. `pictures` are the files of the
    /// figures' `artwork` names. `progress` gets 0…1. Cancelling stops at the next block and removes the
    /// unfinished file.
    public static func write(to url: URL, _ manifest: Manifest, sources: [Source] = [], cover: URL? = nil, pictures: [String: URL] = [:],
                             includeAudio: Bool = false, appVersion: String,
                             hash: (Source) -> String?, isCancelled: @escaping () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        let zip = try StreamingZip.Writer(url: url)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: url) } }
        let total = Double(max(estimatedSize(sources, includeAudio: includeAudio), 1))
        var done: Int64 = 0
        var artworkByAlbum: [String: String] = [:]
        var entries: [Entry] = []
        for (i, s) in sources.enumerated() {
            if isCancelled() { throw Cancelled() }
            let t = s.track
            var art: String?
            if let a = s.artwork {
                let key = albumKey(t)
                if let known = artworkByAlbum[key] { art = known }
                else {
                    let n = "artwork/\(artworkByAlbum.count + 1).img"
                    _ = try zip.add(n, file: a, isCancelled: isCancelled)
                    done += fileSize(a); progress(Double(done) / total)
                    artworkByAlbum[key] = n; art = n
                }
            }
            var audio: String?
            if includeAudio, let file = s.audio {
                let ext = file.pathExtension.isEmpty ? "audio" : file.pathExtension.lowercased()
                let n = String(format: "audio/%03d.", i + 1) + ext
                let base = done
                _ = try zip.add(n, file: file, isCancelled: isCancelled) { written in progress(Double(base + Int64(written)) / total) }
                done += t.fileSize
                audio = n
            }
            var e = Entry(t, position: i + 1)
            e.contentHash = hash(s); e.artwork = art; e.audio = audio
            entries.append(e)
        }
        if isCancelled() { throw Cancelled() }
        var m = manifest
        m.format = format; m.version = version; m.appVersion = appVersion; m.includesAudio = entries.contains { $0.audio != nil }; m.tracks = entries
        m.cover = entries.first(where: { $0.artwork != nil })?.artwork
        if let cover, FileManager.default.fileExists(atPath: cover.path) { _ = try zip.add("artwork/cover.img", file: cover, isCancelled: isCancelled); m.cover = "artwork/cover.img" }
        else { m.customCover = nil }
        for (name, file) in pictures.sorted(by: { $0.key < $1.key }) where FileManager.default.fileExists(atPath: file.path) { _ = try zip.add(name, file: file, isCancelled: isCancelled) }
        _ = try zip.add(manifestName, data: try JSONEncoder.seemless.encode(m))
        _ = try zip.add("README.txt", data: Data(readme(m).utf8))
        try zip.finish()
        finished = true
        progress(1)
    }

    static func readme(_ m: Manifest) -> String {
        let songs = """
        share.json lists the songs in order with their information, length, file size and fingerprint.
        artwork/ holds their pictures.
        """ + (m.includesAudio ? "\naudio/ holds the songs' audio files, numbered in order.\n"
                               : "\nThis package holds no music, only information: songs are found in the receiving library.\n")
        return "Seemless \(m.kind.label.lowercased()) (format \(format), version \(version)): \(m.title).\nOpen this file with Seemless on an iPhone to look at it and import it.\n"
            + (m.tracks.isEmpty ? "share.json holds the information, artwork/ the pictures. This package holds no music.\n" : songs)
    }

    // MARK: import

    /// Reads and checks a package, also a playlist file from Seemless 1.2.x.
    public static func read(_ url: URL) throws -> (manifest: Manifest, reader: StreamingZip.Reader) {
        func fail(_ s: String) -> LoopArchive.FormatError { LoopArchive.FormatError(message: s) }
        func newer(_ v: Int) -> LoopArchive.FormatError { fail("This file was made by a newer Seemless (format version \(v)). Update Seemless to import it.") }
        struct Head: Codable { var format: String; var version: Int }
        let zip: StreamingZip.Reader
        do { zip = try StreamingZip.Reader(url: url) } catch { throw fail("This file is not a Seemless package (\(error.localizedDescription)).") }
        let old = zip.entries[manifestName] == nil
        guard let data = try? zip.data(old ? PlaylistManifest.manifestName : manifestName, limit: 32 << 20),
              let head = try? JSONDecoder.seemless.decode(Head.self, from: data), head.format == (old ? PlaylistManifest.format : format) else {
            throw fail("This file is not a Seemless package.")
        }
        guard head.version <= version else { throw newer(head.version) }
        do {
            if old { return (try JSONDecoder.seemless.decode(PlaylistManifest.self, from: data).manifest, zip) }
            return (try JSONDecoder.seemless.decode(Manifest.self, from: data), zip)
        } catch { throw fail("The file's contents cannot be read: \(error.localizedDescription)") }
    }

    public enum MatchKind: String, Sendable { case fingerprint, file, tags, title }

    public struct Match: Equatable, Sendable {
        public let entry: Entry
        public let trackId: UUID?
        public let kind: MatchKind?
        public var found: Bool { trackId != nil }
    }

    /// Finds each entry in the library, best evidence first: the same fingerprint; the same file size,
    /// length (within a second) and title; the same title and artist with a length within three seconds
    /// (the same album preferred); the same title and artist. Order is the package's.
    public static func match(_ entries: [Entry], library: [Track]) -> [Match] {
        var byHash: [String: Track] = [:], byTitle: [String: [Track]] = [:]
        for t in library {
            if let h = t.contentHash { byHash[h] = byHash[h] ?? t }
            byTitle[TextKey.title(t.title), default: []].append(t)
        }
        return entries.sorted { $0.position < $1.position }.map { e in
            if let h = e.contentHash, let t = byHash[h] { return Match(entry: e, trackId: t.id, kind: .fingerprint) }
            let same = byTitle[TextKey.title(e.title)] ?? []
            if let size = e.fileSize, let t = same.first(where: { $0.fileSize == size && abs($0.durationMs - e.durationMs) <= 1000 }) {
                return Match(entry: e, trackId: t.id, kind: .file)
            }
            let artist = TextKey.artist(e.artist)
            let sameArtist = same.filter { TextKey.artist($0.artist) == artist || (e.albumArtist != nil && TextKey.artist($0.albumArtist) == TextKey.artist(e.albumArtist)) }
            let album = TextKey.fold(e.album ?? "")
            let close = sameArtist.filter { abs($0.durationMs - e.durationMs) <= 3000 }
                .sorted { (TextKey.fold($0.album ?? "") == album ? 0 : 1, abs($0.durationMs - e.durationMs)) < (TextKey.fold($1.album ?? "") == album ? 0 : 1, abs($1.durationMs - e.durationMs)) }
            if let t = close.first { return Match(entry: e, trackId: t.id, kind: .tags) }
            if let t = sameArtist.first { return Match(entry: e, trackId: t.id, kind: .title) }
            return Match(entry: e, trackId: nil, kind: nil)
        }
    }
}

extension Track {
    /// Adds what a shared package says about this very song where nothing is known here. Whatever the user
    /// typed, the file says or the catalogue gave stays as it is. Returns whether anything was added.
    @discardableResult public mutating func fill(from e: SharePackage.Entry) -> Bool {
        let before = self
        func add<T>(_ field: TagField, _ path: WritableKeyPath<Track, T?>, _ value: T?) {
            guard self[keyPath: path] == nil, let value, !editedByUser(field) else { return }
            self[keyPath: path] = value; provenance[field.rawValue] = Track.sharedName
        }
        add(.artist, \.artist, e.artist); add(.album, \.album, e.album); add(.albumArtist, \.albumArtist, e.albumArtist); add(.composer, \.composer, e.composer)
        add(.track, \.trackNumber, e.trackNumber); add(.disc, \.discNumber, e.discNumber); add(.year, \.year, e.year)
        if TextKey.genre(genre) == nil, !editedByUser(.genre), TextKey.genre(e.genre) != nil { setGenres(e.genres ?? [e.genre!]); provenance["genre"] = Track.sharedName }
        trackTotal = trackTotal ?? e.trackTotal; discTotal = discTotal ?? e.discTotal
        if let d = e.dates {
            if dates.original == nil, provenance["originalDate"] == nil, let o = d.original { dates.original = o; provenance["originalDate"] = Track.sharedName }
            dates.release = dates.release ?? d.release; dates.recorded = dates.recorded ?? d.recorded; dates.reissue = dates.reissue ?? d.reissue
        }
        return self != before
    }
    /// A new song whose file came in the package: it is called what the sender calls it, also when the file
    /// itself has no tags or older ones, and the rest is filled in. (Otherwise it would not be recognised as
    /// the shared song, and the next import would add it again.)
    public mutating func describe(as e: SharePackage.Entry) {
        func take<T: Equatable>(_ field: TagField, _ path: WritableKeyPath<Track, T>, _ value: T) {
            guard self[keyPath: path] != value else { return }
            self[keyPath: path] = value; provenance[field.rawValue] = Track.sharedName
        }
        take(.title, \.title, e.title)
        if e.artist != nil { take(.artist, \.artist, e.artist) }
        if e.album != nil { take(.album, \.album, e.album) }
        if e.albumArtist != nil { take(.albumArtist, \.albumArtist, e.albumArtist) }
        fill(from: e)
    }
    public static let sharedName = "Shared package"
}
