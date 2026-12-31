import Foundation

/// Persistent library: tracks, saved loops, analysis results and settings, stored as one JSON
/// document written atomically (a crash mid-write leaves the previous version intact).
///
/// Not thread-safe by itself: the app uses it from the main actor only.
public final class LibraryStore {
    public let directory: URL
    public private(set) var snapshot: LibrarySnapshot
    private var fileURL: URL { directory.appendingPathComponent("library.json") }
    /// Folder where new audio files arrive (see `MusicPlaces`).
    public var musicDirectory: URL { directory.appendingPathComponent("Music", isDirectory: true) }
    /// Folder holding extracted artwork (one JPEG/PNG per track id).
    public var artworkDirectory: URL { directory.appendingPathComponent("Artwork", isDirectory: true) }

    /// The user's folder in Files for the songs, as Artist/Album/Title. Nil: they stay in `musicDirectory`.
    public let filesDirectory: URL?
    public var places: MusicPlaces { MusicPlaces(inbox: musicDirectory, files: filesDirectory) }

    public init(directory: URL, filesDirectory: URL? = nil) throws {
        self.directory = directory; self.filesDirectory = filesDirectory
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: directory.appendingPathComponent("Music", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: directory.appendingPathComponent("Artwork", isDirectory: true), withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("library.json")
        if let data = try? Data(contentsOf: url) {
            do {
                var decoded = try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: data)
                if LibraryMigration.needsBackup(decoded) {
                    // the original document is kept before anything is written in the new schema
                    let backup = directory.appendingPathComponent("library-v\(decoded.schemaVersion)-backup.json")
                    if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
                    LibraryMigration.migrate(&decoded)
                }
                snapshot = decoded
            } catch {
                // keep the unreadable file for recovery instead of overwriting it
                let backup = directory.appendingPathComponent("library-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? fm.copyItem(at: url, to: backup)
                snapshot = LibrarySnapshot()
            }
        } else {
            snapshot = LibrarySnapshot()
        }
    }

    /// Replaces the whole library document (restoring a backup). Call `save()` to write it.
    public func replaceSnapshot(_ s: LibrarySnapshot) { snapshot = s; analysisPlaces = nil }

    public func noteHistoryCleared(at d: Date = Date()) { snapshot.historyClearedAt = Int64(d.timeIntervalSince1970 * 1000) }
    public var recognitions: [RecognitionRecord] { snapshot.recognitions }

    // MARK: followed artists
    public var followedArtists: [FollowedArtist] { snapshot.followedArtists }
    public func isFollowing(_ name: String) -> Bool { snapshot.followedArtists.contains { $0.key == FollowedArtist.key(name) } }
    public func follow(_ name: String, catalogueId: Int? = nil, at date: Date = Date()) {
        let k = FollowedArtist.key(name)
        guard !k.isEmpty else { return }
        if let i = snapshot.followedArtists.firstIndex(where: { $0.key == k }) {
            if snapshot.followedArtists[i].catalogueId == nil { snapshot.followedArtists[i].catalogueId = catalogueId }
            return
        }
        snapshot.followedArtists.append(FollowedArtist(name: name, catalogueId: catalogueId, followedAt: date))
    }
    public func unfollow(_ name: String) { let k = FollowedArtist.key(name); snapshot.followedArtists.removeAll { $0.key == k } }

    // MARK: favourite albums
    public var favoriteAlbums: [FavoriteAlbum] { snapshot.favoriteAlbums }
    public func setFavorite(_ album: AlbumSummary, _ on: Bool, at date: Date = Date()) {
        let had = snapshot.favoriteAlbums.contains { $0.key == album.id.raw }
        guard had != on else { return }
        if on { snapshot.favoriteAlbums.append(FavoriteAlbum(key: album.id.raw, title: album.title, artist: album.artist, favoritedAt: date)) }
        else { snapshot.favoriteAlbums.removeAll { $0.key == album.id.raw } }
    }
    public var favoriteArtists: [FavoriteArtist] { snapshot.favoriteArtists }
    public func setFavorite(_ artist: ArtistSummary, _ on: Bool, at date: Date = Date()) {
        let had = snapshot.favoriteArtists.contains { $0.key == artist.id.raw }
        guard had != on, artist.id.raw != "unknown-artist" else { return }
        if on { snapshot.favoriteArtists.append(FavoriteArtist(key: artist.id.raw, name: artist.name, favoritedAt: date)) }
        else { snapshot.favoriteArtists.removeAll { $0.key == artist.id.raw } }
    }
    /// Favourites go with albums and artists whose songs were renamed. Returns whether anything changed.
    @discardableResult public func followRenames(from old: LibraryIndex, to new: LibraryIndex) -> Bool {
        let l = FavoriteAlbums.following(snapshot.favoriteAlbums, from: old, to: new)
        let a = FavoriteArtists.following(snapshot.favoriteArtists, from: old, to: new)
        guard l != snapshot.favoriteAlbums || a != snapshot.favoriteArtists else { return false }
        snapshot.favoriteAlbums = l; snapshot.favoriteArtists = a
        return true
    }

    public func addRecognition(_ r: RecognitionRecord) { snapshot.recognitions.insert(r, at: 0) }
    public func updateRecognition(_ id: UUID, _ change: (inout RecognitionRecord) -> Void) {
        if let i = snapshot.recognitions.firstIndex(where: { $0.id == id }) { change(&snapshot.recognitions[i]) }
    }
    public func deleteRecognition(_ id: UUID) { snapshot.recognitions.removeAll { $0.id == id } }
    public var mixPreferences: ForYouPreferences {
        get { snapshot.mixPreferences }
        set { snapshot.mixPreferences = newValue }
    }

    public func updateFolders(_ change: (inout [MusicFolder]) -> Void) { change(&snapshot.folders) }
    public var folders: [MusicFolder] { snapshot.folders }

    public func save() throws { try saveJob()() }

    /// The library as it is now, ready to be encoded and written on another thread. Jobs must run in the
    /// order they were made (one serial queue), so that an older library never replaces a newer one.
    public func saveJob() -> () throws -> Void {
        let copy = snapshot, url = fileURL
        return { try JSONEncoder.seemless.encode(copy).write(to: url, options: .atomic) }
    }

    // MARK: tracks

    public var tracks: [Track] { snapshot.tracks }
    public func track(_ id: UUID) -> Track? { snapshot.tracks.first { $0.id == id } }
    public func fileURL(for track: Track) -> URL { places.url(track.fileName) }
    public func artworkURL(for id: UUID) -> URL { artworkDirectory.appendingPathComponent("\(id.uuidString).img") }
    public func isAvailable(_ track: Track) -> Bool { FileManager.default.isReadableFile(atPath: fileURL(for: track).path) }

    public func add(_ track: Track) { snapshot.tracks.append(track) }

    public func update(_ id: UUID, _ change: (inout Track) -> Void) {
        guard let i = snapshot.tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&snapshot.tracks[i])
    }

    /// Removes a track from the library and deletes the app's own copy of its file. Its saved loops
    /// are kept (they carry the track's title) unless `deleteLoops` is set.
    public func remove(_ id: UUID, deleteLoops: Bool) {
        if let t = track(id) {
            // songs played from a music folder belong to the user: only Seemless's own copies are deleted
            if !t.isFromFolder { discard(t.fileName) }
            try? FileManager.default.removeItem(at: artworkURL(for: id))
        }
        snapshot.tracks.removeAll { $0.id == id }
        snapshot.analyses.removeAll { $0.trackId == id }
        analysisPlaces = nil
        if deleteLoops { snapshot.loops.removeAll { $0.trackId == id } }
    }

    public func markPlayed(_ id: UUID, at date: Date = Date()) {
        update(id) { $0.lastPlayedAt = date; $0.playCount += 1 }
    }

    /// Playback of a song began. It counts as a play only once enough of it was heard (see `ListenTracker`).
    public func markStarted(_ id: UUID, at date: Date = Date()) { update(id) { $0.lastPlayedAt = date } }

    public func recentlyPlayed(limit: Int = 25) -> [Track] {
        Array(snapshot.tracks.filter { $0.lastPlayedAt != nil }.sorted { $0.lastPlayedAt! > $1.lastPlayedAt! }.prefix(limit))
    }

    // MARK: loops

    public func loops(for trackId: UUID) -> [SavedLoop] {
        snapshot.loops.filter { $0.trackId == trackId }.sorted { $0.createdAt < $1.createdAt }
    }

    public var allLoops: [SavedLoop] { snapshot.loops.sorted { $0.createdAt > $1.createdAt } }

    /// Saves a new loop and makes it the track's chosen loop.
    @discardableResult
    public func saveLoop(_ loop: SavedLoop, select: Bool = true) -> SavedLoop {
        snapshot.loops.append(loop)
        if select { update(loop.trackId) { $0.selectedLoopId = loop.id } }
        return loop
    }

    /// Replaces the boundaries (or name) of an existing loop.
    public func updateLoop(_ id: UUID, _ change: (inout SavedLoop) -> Void) {
        guard let i = snapshot.loops.firstIndex(where: { $0.id == id }) else { return }
        change(&snapshot.loops[i])
    }

    public func deleteLoop(_ id: UUID) {
        snapshot.loops.removeAll { $0.id == id }
        for i in snapshot.tracks.indices where snapshot.tracks[i].selectedLoopId == id { snapshot.tracks[i].selectedLoopId = nil }
    }

    public func selectLoop(_ id: UUID?, for trackId: UUID) { update(trackId) { $0.selectedLoopId = id } }

    // MARK: analysis

    public func analysis(for trackId: UUID) -> AnalysisRecord? {
        if analysisPlaces == nil || analysisPlaces!.count != snapshot.analyses.count {
            analysisPlaces = Dictionary(snapshot.analyses.enumerated().map { ($1.trackId, $0) }, uniquingKeysWith: { a, _ in a })
        }
        return analysisPlaces![trackId].map { snapshot.analyses[$0] }
    }
    /// Where each song's analysis is: lists ask for every song they show. Nil: to be made again.
    private var analysisPlaces: [UUID: Int]?

    public func setAnalysis(_ record: AnalysisRecord) {
        snapshot.analyses.removeAll { $0.trackId == record.trackId }
        snapshot.analyses.append(record)
        analysisPlaces = nil
    }

    // MARK: playlists

    public var playlists: [Playlist] { snapshot.playlists }
    @discardableResult
    public func createPlaylist(_ name: String, trackIds: [UUID] = [], createdAt: Date = Date()) -> Playlist {
        let p = Playlist(name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Playlist" : name, trackIds: trackIds, createdAt: createdAt)
        snapshot.playlists.append(p)
        return p
    }
    public func updatePlaylist(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let i = snapshot.playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&snapshot.playlists[i]); snapshot.playlists[i].updatedAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    }
    /// Favourite or not; does not count as changing the playlist's songs (updatedAt is kept).
    public func setPlaylistFavorite(_ id: UUID, _ on: Bool, at date: Date = Date()) {
        guard let i = snapshot.playlists.firstIndex(where: { $0.id == id }) else { return }
        let whole = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        if on { if snapshot.playlists[i].favoritedAt == nil { snapshot.playlists[i].favoritedAt = whole } }
        else { snapshot.playlists[i].favoritedAt = nil }
    }
    public func deletePlaylist(_ id: UUID) { snapshot.playlists.removeAll { $0.id == id } }
    public func addToPlaylist(_ id: UUID, _ trackIds: [UUID]) { updatePlaylist(id) { $0.trackIds += trackIds } }
    /// Adds the songs the playlist does not have yet and returns them.
    @discardableResult public func addNewToPlaylist(_ id: UUID, _ trackIds: [UUID]) -> [UUID] {
        guard let p = snapshot.playlists.first(where: { $0.id == id }) else { return [] }
        let new = PlaylistAdding.newTracks(trackIds, existing: p.trackIds)
        if !new.isEmpty { updatePlaylist(id) { $0.trackIds += new } }
        return new
    }
    /// Takes back songs just added (their last occurrence).
    public func removeRecentlyAdded(_ id: UUID, _ trackIds: [UUID]) { updatePlaylist(id) { $0.trackIds = PlaylistAdding.removingLast(trackIds, from: $0.trackIds) } }

    public var smartPlaylists: [SmartPlaylist] { snapshot.smartPlaylists }
    public func saveSmartPlaylist(_ p: SmartPlaylist) {
        snapshot.smartPlaylists.removeAll { $0.id == p.id }
        snapshot.smartPlaylists.append(p)
    }
    public func deleteSmartPlaylist(_ id: String) { snapshot.smartPlaylists.removeAll { $0.id == id } }

    public func setPlayback(_ p: PlaybackSnapshot?) { snapshot.playback = p }

    // MARK: milestones, Rotation, Replay

    public var milestones: [String: LocalDate] { snapshot.milestones }
    /// Insert-only: a milestone is never moved or removed.
    public func storeMilestones(_ states: [MilestoneState]) -> [MilestoneState] {
        let new = Milestones.newlyReached(states, stored: snapshot.milestones)
        for m in new { snapshot.milestones[m.id] = m.reachedOn }
        return new
    }
    public var mixShelf: MixShelf { get { snapshot.mixShelf } set { snapshot.mixShelf = newValue } }
    public var rotation: RotationState { get { snapshot.rotation } set { snapshot.rotation = newValue } }
    public var replays: [String: Replay] { get { snapshot.replays } set { snapshot.replays = newValue } }

    // MARK: settings

    public var settings: PlayerSettings {
        get { snapshot.settings }
        set { snapshot.settings = newValue }
    }
}

/// Which loop plays for a track, and why.
public struct ResolvedLoop: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case saved(UUID), detected(rank: Int) }
    public let region: LoopRegion
    public let source: Source
    public let sampleRate: Int
    public var startMs: Int64 { region.startFrame * 1000 / Int64(sampleRate) }
    public var endMs: Int64 { region.endFrame * 1000 / Int64(sampleRate) }
}

public enum LoopResolver {
    /// The loop to play for `track`: the chosen saved loop, otherwise (if allowed) the best detected one
    /// from a current analysis. Frames are converted to `decodeRate` when the decoder's rate differs.
    public static func resolve(track: Track, loops: [SavedLoop], analysis: AnalysisRecord?, settings: PlayerSettings,
                               decodeRate: Int) -> ResolvedLoop? {
        func convert(_ f: Int64, from rate: Int) -> Int64 {
            rate == decodeRate ? f : Int64((Double(f) * Double(decodeRate) / Double(rate)).rounded())
        }
        func xfFrames(_ ms: Int) -> Int {
            let use = settings.crossfadeOverrideMs ?? ms
            return Int(Double(use) * Double(decodeRate) / 1000)
        }
        if let id = track.selectedLoopId, let l = loops.first(where: { $0.id == id }) {
            let s = convert(l.startFrame, from: l.sampleRate), e = convert(l.endFrame, from: l.sampleRate)
            guard e > s else { return nil }
            return ResolvedLoop(region: LoopRegion(startFrame: s, endFrame: e, crossfadeFrames: xfFrames(l.crossfadeMs), correlation: l.correlation),
                                source: .saved(l.id), sampleRate: decodeRate)
        }
        guard settings.useDetectedLoopByDefault, let a = analysis, a.isCurrent, a.fileSize == track.fileSize,
              let best = a.result.candidates.first else { return nil }
        let s = convert(best.startFrame, from: best.sampleRate), e = convert(best.endFrame, from: best.sampleRate)
        guard e > s else { return nil }
        return ResolvedLoop(region: LoopRegion(startFrame: s, endFrame: e, crossfadeFrames: xfFrames(best.crossfadeMs), correlation: best.seamCorrelation),
                            source: .detected(rank: 0), sampleRate: decodeRate)
    }
}

extension JSONEncoder {
    public static var seemless: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }
}

extension JSONDecoder {
    public static var seemless: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
