import Foundation

/// A playlist to carry from one iPhone to another (format "seemless-playlist", version 1): a ZIP with
/// the extension `.seemlessplaylist` holding `playlist.json`, the songs' artwork under `artwork/`, a
/// `README.txt`, and, only when the user chose to include them, the audio files under `audio/`.
/// Without audio the package is information only: the receiving iPhone matches each song against its
/// own library (fingerprint, then file size and length, then tags) and lists the songs it does not
/// have. With audio, songs it does not have can be added from the package: always as new files, never
/// over an existing one. The layout is documented in DATA_BACKUP_FORMAT.md.
public enum PlaylistPackage {
    public static let format = "seemless-playlist"
    public static let version = 1
    public static let fileExtension = "seemlessplaylist"
    public static let manifestName = "playlist.json"

    public struct Info: Codable, Equatable, Sendable {
        public var name: String
        public var description: String?
        public var createdAt: Date?
        /// The entry pictured as the playlist's cover (an `artwork/` file), if any.
        public var cover: String?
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
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public var format: String
        public var version: Int
        public var exportedAt: Date
        public var appVersion: String
        public var includesAudio: Bool
        public var playlist: Info
        public var tracks: [Entry]
    }

    /// One song to export: the track, its audio file and its artwork file (if it has one).
    public struct Source {
        public var track: Track
        public var audio: URL
        public var artwork: URL?
        public init(track: Track, audio: URL, artwork: URL?) { self.track = track; self.audio = audio; self.artwork = artwork }
    }

    public struct Cancelled: Error {}

    // MARK: export

    /// Bytes the package will take (audio only when included; artwork counted once per album).
    public static func estimatedSize(_ sources: [Source], includeAudio: Bool) -> Int64 {
        var seen = Set<String>(), total: Int64 = 16_384
        for s in sources {
            if includeAudio { total += s.track.fileSize }
            if let a = s.artwork, seen.insert(albumKey(s.track)).inserted { total += fileSize(a) }
        }
        return total
    }

    static func fileSize(_ u: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size]) as? NSNumber)?.int64Value ?? 0 }
    static func albumKey(_ t: Track) -> String { TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString }

    /// Writes the package to `url` (replacing nothing: `url` must not exist yet). `progress` gets 0…1.
    /// Cancelling stops at the next block and removes the unfinished file.
    public static func write(to url: URL, name: String, sources: [Source], includeAudio: Bool, appVersion: String,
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
            if includeAudio {
                let ext = s.audio.pathExtension.isEmpty ? "audio" : s.audio.pathExtension.lowercased()
                let n = String(format: "audio/%03d.", i + 1) + ext
                let base = done
                _ = try zip.add(n, file: s.audio, isCancelled: isCancelled) { written in progress(Double(base + Int64(written)) / total) }
                done += t.fileSize
                audio = n
            }
            entries.append(Entry(position: i + 1, title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, trackNumber: t.trackNumber,
                                 discNumber: t.discNumber, year: t.year, genre: t.genre, durationMs: t.durationMs, format: t.format, fileSize: t.fileSize,
                                 contentHash: hash(s), catalogueTrackId: t.catalogue?.trackId, catalogueAlbumId: t.catalogue?.albumId,
                                 appleMusicURL: t.catalogue?.albumURL ?? t.catalogue?.trackURL, artwork: art, audio: audio))
        }
        if isCancelled() { throw Cancelled() }
        let manifest = Manifest(format: format, version: version, exportedAt: Date(), appVersion: appVersion, includesAudio: includeAudio,
                                playlist: Info(name: name, description: nil, createdAt: nil, cover: entries.first(where: { $0.artwork != nil })?.artwork), tracks: entries)
        _ = try zip.add(manifestName, data: try JSONEncoder.seemless.encode(manifest))
        _ = try zip.add("README.txt", data: Data(readme(includeAudio).utf8))
        try zip.finish()
        finished = true
        progress(1)
    }

    static func readme(_ audio: Bool) -> String {
        """
        Seemless playlist (format \(format), version \(version)).
        Open this file with Seemless on an iPhone to import the playlist.
        playlist.json lists the songs in order with their tags, length, file size and fingerprint.
        artwork/ holds the songs' artwork.
        """ + (audio ? "\naudio/ holds the songs' audio files, numbered in playlist order.\n" : "\nThis package holds no audio: songs are found in the receiving library.\n")
    }

    // MARK: import

    /// Reads and checks the manifest.
    public static func read(_ url: URL) throws -> (manifest: Manifest, reader: StreamingZip.Reader) {
        let zip: StreamingZip.Reader
        do { zip = try StreamingZip.Reader(url: url) } catch { throw LoopArchive.FormatError(message: "This file is not a Seemless playlist (\(error.localizedDescription)).") }
        guard zip.entries[manifestName] != nil, let data = try? zip.data(manifestName, limit: 32 << 20),
              let m = try? JSONDecoder.seemless.decode(Manifest.self, from: data), m.format == format else {
            throw LoopArchive.FormatError(message: "This file is not a Seemless playlist.")
        }
        guard m.version <= version else { throw LoopArchive.FormatError(message: "This playlist was made by a newer Seemless (format version \(m.version)). Update Seemless to import it.") }
        return (m, zip)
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
