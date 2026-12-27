import Foundation

/// One version of one thing: when it was changed, and on which iPhone. Versions are ordered by time; a
/// device always writes a time later than any it has seen, so a wrong clock cannot make its changes lose.
public struct SyncVersion: Codable, Equatable, Comparable, Sendable {
    public var stamp: Int64
    public var device: String
    public init(_ stamp: Int64, _ device: String) { self.stamp = stamp; self.device = device }
    public static func < (a: SyncVersion, b: SyncVersion) -> Bool { a.stamp != b.stamp ? a.stamp < b.stamp : a.device < b.device }
}

/// What a device publishes about one thing. A deletion is an entry too, so that an iPhone that was offline
/// for months cannot bring back what was deleted meanwhile.
public struct SyncEntry: Codable, Equatable, Sendable {
    public var v: SyncVersion
    /// The newest change of each device this version was made with (device → stamp). When neither of two
    /// versions knows the other's newest change, both iPhones changed the thing independently.
    public var knows: [String: Int64]
    public var deleted: Bool?
    /// JSON; nil when deleted.
    public var value: String?
}

/// Play counts of one song on one device (merged by taking the larger, not by version).
public struct SyncCounts: Codable, Equatable, Sendable { public var plays: Int; public var skips: Int; public var last: Date? }

/// One file a device writes. No device ever writes into another's folder, so two iPhones syncing at the same
/// moment cannot damage each other's file.
public struct SyncDocument: Codable, Equatable, Sendable {
    public static let format = "seemless-sync"
    public static let version = 1
    public var format = SyncDocument.format
    public var version = SyncDocument.version
    public var device: String
    public var deviceName: String
    public var appVersion: String
    public var entries: [String: SyncEntry] = [:]
    public var counts: [String: SyncCounts] = [:]
    /// The device's own track ids and the shared names of those songs.
    public var trackKeys: [String: String] = [:]
    /// Listens recorded on this device (history files only).
    public var listens: [ListenRecord] = []
    public init(device: String, deviceName: String, appVersion: String) { self.device = device; self.deviceName = deviceName; self.appVersion = appVersion }

    public struct Unreadable: LocalizedError { public let message: String; public var errorDescription: String? { message } }
    public static func decode(_ data: Data) throws -> SyncDocument {
        struct Head: Codable { var format: String; var version: Int }
        guard let h = try? JSONDecoder.seemless.decode(Head.self, from: data), h.format == format else { throw Unreadable(message: "A file in the sync folder is not Seemless's, or is not complete yet.") }
        guard h.version <= version else { throw Unreadable(message: "The other iPhone has a newer Seemless. Update this one to sync again.") }
        return try JSONDecoder.seemless.decode(SyncDocument.self, from: data)
    }
    public func encoded() throws -> Data { try JSONEncoder.seemless.encode(self) }
}

/// What this device remembers about earlier syncs: the version of everything as it was last seen here. It is
/// what tells a change made on this iPhone from one that came from the other.
public struct SyncLedger: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var v: SyncVersion
        public var knows: [String: Int64]
        public var deleted: Bool = false
        /// Deleted on the other iPhone, but kept here because the song's music is on this one.
        public var kept: Bool = false
        /// How the value looked here after the last sync; "-" when it could not be shown here.
        public var digest: String
        /// A playlist's songs as both sides last had them, for merging changes made on both.
        public var base: [String]?
    }
    public var device: String
    /// Nothing has been synced yet.
    public var initial = true
    public var entries: [String: Entry] = [:]
    /// Track id → the song's shared name; kept for removed songs, whose loops may remain.
    public var songKeys: [String: String] = [:]
    /// Shared names (also other versions' names) → track id.
    public var aliases: [String: String] = [:]
    /// Pictures still to be fetched: track or playlist-picture id, or "photo" → the picture's digest.
    public var pending: [String: String] = [:]
    public var conflicts: [Conflict] = []
    public struct Conflict: Codable, Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var at: Date
        public var what: String
        public var result: String
    }
    public init(device: String = String(UUID().uuidString.prefix(8))) { self.device = device }
}

/// Everything that takes part in a sync, as the app holds it.
public struct SyncState: Equatable, Sendable {
    public var snapshot: LibrarySnapshot
    public var history: [ListenRecord]
    public var artistInfo: ArtistProfileStore
    /// Digest of the profile picture.
    public var photo: String?
    /// Digests of the pictures in the Artwork folder, by track id or playlist-picture id.
    public var pictures: [UUID: String]
    public init(snapshot: LibrarySnapshot, history: [ListenRecord] = [], artistInfo: ArtistProfileStore = .init(), photo: String? = nil, pictures: [UUID: String] = [:]) {
        self.snapshot = snapshot; self.history = history; self.artistInfo = artistInfo; self.photo = photo; self.pictures = pictures
    }
}

public struct SyncReport: Equatable, Sendable {
    /// Changes taken over from other iPhones, and changes of this one now published.
    public var received = 0, sent = 0
    public var newListens = 0
    /// Songs added without music.
    public var newSongs = 0
    public var conflicts = 0
    /// The picture of the profile was removed on the other iPhone.
    public var photoRemoved = false
    public init() {}
}

public enum SyncOutcome {
    case merged(state: SyncState, ledger: SyncLedger, documents: [String: SyncDocument], report: SyncReport)
    /// Most of what was synced before is gone from this iPhone (a new or restored library?). Nothing was
    /// changed or published; the user decides whether that was meant.
    case unexpectedDeletions(count: Int)
}

extension Track {
    /// A song known from another iPhone whose music is not on this one.
    public static let placeholderPrefix = "unavailable-"
    public var isPlaceholder: Bool { fileName.hasPrefix(Track.placeholderPrefix) }
}

extension LibraryStore {
    /// Music was imported for a song that is in the library without it: the song gets the file and keeps
    /// everything known about it. Returns the song, or nil when no such song waits for music.
    public func attachAudio(_ new: Track, isMissing: (Track) -> Bool) -> Track? {
        let waiting = tracks.filter { $0.isPlaceholder || ($0.contentHash != nil && $0.contentHash == new.contentHash && !$0.isFromFolder) }.filter(isMissing)
        guard !waiting.isEmpty else { return nil }
        let entry = SharePackage.Entry(new)
        guard let m = SharePackage.match([entry], library: waiting).first, let id = m.trackId, let old = track(id), m.isSameVersion(old) else { return nil }
        update(id) { t in
            let edited = Set(TagField.allCases.filter { t.editedByUser($0) })
            let known = t.tagSnapshot
            t.fileName = new.fileName; t.folderId = new.folderId; t.relativePath = new.relativePath
            t.durationMs = new.durationMs; t.format = new.format; t.sampleRate = new.sampleRate; t.channels = new.channels; t.bitDepth = new.bitDepth
            t.fileSize = new.fileSize; t.contentHash = new.contentHash ?? t.contentHash; t.lyrics = new.lyrics; t.loudness = nil; t.mixAnalysis = nil
            t.tagsWrittenToFile = false; t.tagReader = new.tagReader
            if !edited.isEmpty { t.originalTags = new.tagSnapshot; t.libraryOnlyFields = edited.map(\.rawValue).sorted(); t.apply(known) }
        }
        return track(id)
    }
}

extension SharePackage.Entry {
    /// What identifies a song and describes it (no pictures, no audio).
    public init(_ t: Track, position: Int = 1) {
        self.init(position: position, title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, trackNumber: t.trackNumber, discNumber: t.discNumber,
                  year: t.year, genre: t.genre, durationMs: t.durationMs, format: t.format, fileSize: t.fileSize, contentHash: t.contentHash,
                  catalogueTrackId: t.catalogue?.trackId, catalogueAlbumId: t.catalogue?.albumId, appleMusicURL: t.catalogue?.trackURL ?? t.catalogue?.albumURL,
                  composer: t.composer, genres: t.moreGenres.isEmpty ? nil : t.allGenres, dates: t.dates.isEmpty ? nil : t.dates,
                  trackTotal: t.trackTotal, discTotal: t.discTotal, provenance: t.provenance.isEmpty ? nil : t.provenance)
    }
}

extension SharePackage.Match {
    /// Strict enough to treat both as one song for good: the same file, or the same recording on the same album.
    public func isSameVersion(_ t: Track) -> Bool {
        switch kind {
        case .fingerprint, .file: return true
        case .tags: return TextKey.fold(t.album ?? "") == TextKey.fold(entry.album ?? "")
        default: return false
        }
    }
}

/// A JSON value, for settings that are compared and merged one by one.
enum JSONValue: Codable, Equatable {
    case null, bool(Bool), int(Int64), double(Double), string(String), array([JSONValue]), object([String: JSONValue])
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null } else if let b = try? c.decode(Bool.self) { self = .bool(b) } else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let x = try? c.decode(Double.self) { self = .double(x) } else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) } else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil(); case .bool(let b): try c.encode(b); case .int(let i): try c.encode(i); case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s); case .array(let a): try c.encode(a); case .object(let o): try c.encode(o)
        }
    }
}
