import Foundation

/// Full Seemless backups: one versioned ZIP with a manifest, the library document (songs and their
/// edited information, saved loops, playlists, smart playlists, analyses, milestones, every
/// setting — theme, accent, sort orders, EQ, normalisation…), listening history, the profile picture,
/// readable statistics, artwork, and optionally the audio files. "Export My Seemless Profile" and
/// Backup & Restore write the same file. Format: ios/DATA_BACKUP_FORMAT.md.
///
/// Never included: Last.fm / ListenBrainz sign-ins (they live in the Keychain) and the pending
/// scrobble queue; music-folder access (security-scoped bookmarks only work on the device that made
/// them). After a restore the user signs in again and re-grants folder access.
public enum LibraryBackup {
    public static let format = "seemless-backup"
    public static let formatVersion = 1

    public struct Manifest: Codable, Equatable, Sendable {
        public var format: String
        public var formatVersion: Int
        public var appVersion: String
        public var platform: String
        public var createdAt: Date
        public var schemaVersion: Int
        public var sections: [String]
        public var files: [FileEntry]
        public var media: Media
        public var excluded: [String]

        public struct FileEntry: Codable, Equatable, Sendable {
            public var path: String
            public var size: UInt64
            public var sha256: String
            public var kind: String
        }
        public struct Media: Codable, Equatable, Sendable {
            public var tracks: Int
            public var audioIncluded: Bool
            public var audioFiles: Int
            public var audioBytes: UInt64
            public var artworkFiles: Int
            public var loops: Int
            public var playlists: Int
            public var historyRecords: Int
        }
    }

    public struct Progress: Sendable {
        public var done: UInt64
        public var total: UInt64
        public var step: String
    }

    public struct BackupError: LocalizedError, Equatable {
        public let message: String
        public init(_ m: String) { message = m }
        public var errorDescription: String? { message }
    }

    static let photoPath = "profile/photo.jpg"

    // MARK: size estimate

    public struct Estimate: Equatable, Sendable { public var withoutAudio: UInt64; public var audio: UInt64; public var audioFiles: Int }

    /// What a backup will take, with and without the audio (songs played from folders are never copied).
    public static func estimate(_ snap: LibrarySnapshot, music: MusicPlaces, artworkDirectory: URL, historyBytes: UInt64) -> Estimate {
        let fm = FileManager.default
        func size(_ u: URL) -> UInt64 { (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.uint64Value ?? 0 }
        var audio: UInt64 = 0, n = 0, art: UInt64 = 0
        for t in snap.tracks {
            if !t.isFromFolder { let s = size(music.url(t.fileName)); if s > 0 { audio += s; n += 1 } }
        }
        for id in artworkIds(snap) { art += size(artworkDirectory.appendingPathComponent("\(id.uuidString).img")) }
        let doc = UInt64((try? JSONEncoder.seemless.encode(snap).count) ?? 0)
        return Estimate(withoutAudio: doc + art + historyBytes + 4096, audio: audio, audioFiles: n)
    }

    /// A song's file name inside a backup, whatever folder it is in here.
    static func flat(_ t: Track) -> String {
        guard t.fileName.contains("/") else { return t.fileName }
        let ext = (t.fileName as NSString).pathExtension
        return t.id.uuidString + (ext.isEmpty ? "" : "." + ext)
    }

    /// Every picture the library refers to: songs' artwork and pictures chosen for playlists.
    static func artworkIds(_ s: LibrarySnapshot) -> [UUID] { s.tracks.filter(\.hasArtwork).map(\.id) + s.playlists.compactMap(\.artworkId) }

    // MARK: export

    /// Writes a backup to `url`. Folder bookmarks are removed from the copy of the library document.
    @discardableResult
    public static func export(snapshot: LibrarySnapshot, history: [ListenRecord], music: MusicPlaces, artworkDirectory: URL,
                              includeAudio: Bool, appVersion: String, platform: String = "iOS", to url: URL, now: Date = Date(),
                              artistInfo: ArtistProfileStore? = nil, profilePhoto: URL? = nil, summary: ProfileSummary? = nil,
                              isCancelled: () -> Bool = { false }, progress: (Progress) -> Void = { _ in }) throws -> Manifest {
        var snap = snapshot
        for i in snap.folders.indices { snap.folders[i].bookmark = Data() }
        let sources = Dictionary(snapshot.tracks.map { ($0.id, music.url($0.fileName)) }, uniquingKeysWith: { a, _ in a })
        for i in snap.tracks.indices { snap.tracks[i].fileName = flat(snap.tracks[i]) }
        snap.playback = nil
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial")
        try? fm.removeItem(at: tmp)
        let zip = try StreamingZip.Writer(url: tmp)
        var files: [Manifest.FileEntry] = []
        var ok = false
        defer { if !ok { try? fm.removeItem(at: tmp) } }

        let est = estimate(snapshot, music: music, artworkDirectory: artworkDirectory, historyBytes: 0)
        let total = est.withoutAudio + (includeAudio ? est.audio : 0)
        var done: UInt64 = 0
        func add(_ path: String, data: Data, kind: String) throws {
            let h = try zip.add(path, data: data)
            files.append(.init(path: path, size: UInt64(data.count), sha256: h, kind: kind))
            done += UInt64(data.count); progress(Progress(done: done, total: total, step: kind))
        }
        try add("data/library.json", data: try JSONEncoder.seemless.encode(snap), kind: "library")
        try add("data/history.json", data: try JSONEncoder.seemless.encode(history), kind: "history")
        if let info = artistInfo, !info.profiles.isEmpty { try add("data/artist-info.json", data: try JSONEncoder.seemless.encode(info), kind: "artistInfo") }
        if let summary { try add("data/statistics.json", data: try JSONEncoder.seemless.encode(summary), kind: "statistics") }
        var hasPhoto = false
        if let u = profilePhoto, let d = try? Data(contentsOf: u) { try add(photoPath, data: d, kind: "profilePhoto"); hasPhoto = true }

        var artworkCount = 0, audioCount = 0, audioBytes: UInt64 = 0
        for id in artworkIds(snap) {
            let src = artworkDirectory.appendingPathComponent("\(id.uuidString).img")
            guard fm.fileExists(atPath: src.path) else { continue }
            let path = "artwork/\(id.uuidString).img"
            let base = done
            let h = try zip.add(path, file: src, isCancelled: isCancelled) { progress(Progress(done: base + $0, total: total, step: "artwork")) }
            let s = zip.written[path]?.size ?? 0
            files.append(.init(path: path, size: s, sha256: h, kind: "artwork")); done += s; artworkCount += 1
        }
        if includeAudio {
            for t in snap.tracks where !t.isFromFolder {
                guard let src = sources[t.id], fm.fileExists(atPath: src.path) else { continue }
                let path = "audio/\(t.fileName)"
                let base = done
                let h = try zip.add(path, file: src, isCancelled: isCancelled) { progress(Progress(done: base + $0, total: total, step: "audio")) }
                let s = zip.written[path]?.size ?? 0
                files.append(.init(path: path, size: s, sha256: h, kind: "audio")); done += s; audioCount += 1; audioBytes += s
            }
        }
        var sections = ["library", "songs", "metadata", "loops", "playlists", "smartPlaylists", "analyses", "milestones", "settings", "history", "artwork"]
        if includeAudio { sections.append("audio") }
        if let info = artistInfo, !info.profiles.isEmpty { sections.append("artistInfo") }
        sections += ["playlistFavorites", "playlistArtwork", "recognitions", "mixPreferences", "followedArtists", "favoriteAlbums", "favoriteArtists", "rotation", "replays"]
        if summary != nil { sections.append("statistics") }
        if hasPhoto { sections.append("profilePhoto") }
        let manifest = Manifest(format: format, formatVersion: formatVersion, appVersion: appVersion, platform: platform, createdAt: now,
                                schemaVersion: snap.schemaVersion, sections: sections, files: files,
                                media: .init(tracks: snap.tracks.count, audioIncluded: includeAudio, audioFiles: audioCount, audioBytes: audioBytes,
                                             artworkFiles: artworkCount, loops: snap.loops.count, playlists: snap.playlists.count, historyRecords: history.count),
                                excluded: ["Last.fm and ListenBrainz sign-ins (Keychain): sign in again after restoring",
                                           "Pending scrobbles", "Music-folder access: choose the folders again after restoring",
                                           includeAudio ? "Songs played from music folders (they stay in their folders)" : "Audio files (not chosen for this backup)"])
        let enc = JSONEncoder.seemless
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        _ = try zip.add("manifest.json", data: try enc.encode(manifest))
        try zip.finish()
        try? fm.removeItem(at: url)
        try fm.moveItem(at: tmp, to: url)
        ok = true
        return manifest
    }

    // MARK: inspect

    public struct Summary: Equatable, Sendable {
        public var manifest: Manifest
        public var snapshot: LibrarySnapshot
        public var history: [ListenRecord]
        /// Cached artist information, when the backup has it.
        public var artistInfo: ArtistProfileStore?
        /// Songs whose audio is in the backup.
        public var audioTrackIds: Set<UUID>
        public var hasPhoto = false
    }

    /// Opens a backup, checks format, version and every file's checksum, and decodes its contents.
    /// Nothing is changed. Throws with a readable reason when anything does not match.
    public static func inspect(_ url: URL, isCancelled: () -> Bool = { false }) throws -> Summary {
        let zip: StreamingZip.Reader
        do { zip = try StreamingZip.Reader(url: url) } catch { throw BackupError("This file is not a Seemless backup (\(error.localizedDescription)).") }
        guard zip.entries["manifest.json"] != nil else { throw BackupError("This ZIP has no Seemless manifest; it is not a Seemless backup.") }
        let m: Manifest
        do { m = try JSONDecoder.seemless.decode(Manifest.self, from: try zip.data("manifest.json")) }
        catch { throw BackupError("The backup's manifest cannot be read: \(error.localizedDescription)") }
        guard m.format == format else { throw BackupError("This is not a Seemless backup (format “\(m.format)”).") }
        guard m.formatVersion <= formatVersion else {
            throw BackupError("This backup was made by a newer Seemless (\(m.appVersion), backup format \(m.formatVersion)). Update Seemless to restore it.")
        }
        guard m.schemaVersion <= LibrarySnapshot.currentSchema else {
            throw BackupError("This backup holds a newer library format (\(m.schemaVersion)). Update Seemless to restore it.")
        }
        for f in m.files {
            if isCancelled() { throw CocoaError(.userCancelled) }
            guard let e = zip.entries[f.path], e.size == f.size else { throw BackupError("The backup is incomplete: \(f.path) is missing or has the wrong size.") }
            let h: String
            do { h = try zip.sha256(f.path) } catch { throw BackupError("The backup is damaged: \(error.localizedDescription)") }
            guard h == f.sha256 else { throw BackupError("The backup is damaged: \(f.path) does not match its checksum.") }
        }
        var snap: LibrarySnapshot
        do { snap = try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: try zip.data("data/library.json")) }
        catch { throw BackupError("The library in the backup cannot be read: \(error.localizedDescription)") }
        if LibraryMigration.needsBackup(snap) { LibraryMigration.migrate(&snap) }
        // names in a backup have no folders; one that has does not come from Seemless and must not lead out of its folder
        for i in snap.tracks.indices { snap.tracks[i].fileName = flat(snap.tracks[i]) }
        let history = (try? JSONDecoder.seemless.decode([ListenRecord].self, from: try zip.data("data/history.json"))) ?? []
        let audio = Set(m.files.filter { $0.kind == "audio" }.map { String($0.path.dropFirst("audio/".count)) })
        let ids = Set(snap.tracks.filter { audio.contains($0.fileName) }.map(\.id))
        let info = zip.entries["data/artist-info.json"] == nil ? nil : (try? JSONDecoder.seemless.decode(ArtistProfileStore.self, from: try zip.data("data/artist-info.json")))
        return Summary(manifest: m, snapshot: snap, history: history, artistInfo: info, audioTrackIds: ids, hasPhoto: zip.entries[photoPath] != nil)
    }

    // MARK: restore

    public enum Mode: String, Sendable { case merge, replace }

    public struct Plan: Equatable, Sendable {
        public var snapshot: LibrarySnapshot
        public var history: [ListenRecord]
        /// Backup file names to extract into Music (audio) — only for songs taken from the backup.
        public var audioToRestore: [String]
        /// The profile picture comes from the backup.
        public var photo = false
        /// Track ids whose artwork comes from the backup.
        public var artworkToRestore: [UUID]
        /// Seemless's own copies that a replace removes (listed for the confirmation; never in a merge).
        public var removedTrackIds: [UUID]
        public var added: Int, updated: Int, duplicatesSkipped: Int, withoutAudio: Int
    }

    /// Decides the restored library. Merge keeps everything already here and adds what the backup has
    /// (a song already present — same id, or the same audio — is kept once, with favourites, ratings,
    /// play counts and edits combined). Replace makes the library exactly the backup's.
    public static func plan(current: LibrarySnapshot, currentHistory: [ListenRecord], backup s: Summary, mode: Mode,
                            restoreSettings: Bool, hasPhoto: Bool = false, musicFileExists: (String) -> Bool) -> Plan {
        let b = s.snapshot
        var out: LibrarySnapshot
        var added = 0, updated = 0, dups = 0
        var audio: [String] = [], art: [UUID] = [], removed: [UUID] = []
        /// backup track id → id it maps to here
        var idMap: [UUID: UUID] = [:]
        switch mode {
        case .replace:
            out = b
            out.folders = current.folders.filter { f in b.folders.contains { $0.id == f.id } }
            let keep = Set(b.tracks.map(\.id))
            removed = current.tracks.filter { !keep.contains($0.id) && !$0.isFromFolder }.map(\.id)
            for t in b.tracks { idMap[t.id] = t.id }
            // a song whose music is here keeps its file
            let mine = Dictionary(current.tracks.filter { !$0.isFromFolder }.map { ($0.id, $0.fileName) }, uniquingKeysWith: { a, _ in a })
            for i in out.tracks.indices where !out.tracks[i].isFromFolder { if let f = mine[out.tracks[i].id], musicFileExists(f) { out.tracks[i].fileName = f } }
            added = b.tracks.count
            if !restoreSettings { out.settings = current.settings }
        case .merge:
            out = current
            var byId: [UUID: Int] = [:], byHash: [String: Int] = [:]
            for (i, t) in out.tracks.enumerated() { byId[t.id] = i; if let h = t.contentHash { byHash[h] = i } }
            // songs known by neither id nor fingerprint: the same recording on the same album is the same song
            let unknown = b.tracks.filter { byId[$0.id] == nil && ($0.contentHash.map { byHash[$0] == nil } ?? true) }
            var byTags: [UUID: Int] = [:], taken = Set(b.tracks.compactMap { byId[$0.id] ?? $0.contentHash.flatMap { byHash[$0] } })
            for m in SharePackage.match(unknown.enumerated().map { SharePackage.Entry($1, position: $0) }, library: current.tracks) {
                guard let id = m.trackId, let i = byId[id], m.isSameVersion(out.tracks[i]), taken.insert(i).inserted else { continue }
                byTags[unknown[m.entry.position].id] = i
            }
            for t in b.tracks {
                if let i = byId[t.id] ?? t.contentHash.flatMap({ byHash[$0] }) ?? byTags[t.id] {
                    if out.tracks[i].id != t.id { dups += 1 }
                    idMap[t.id] = out.tracks[i].id
                    let before = out.tracks[i]
                    out.tracks[i] = combine(here: out.tracks[i], backup: t)
                    if out.tracks[i] != before { updated += 1 }
                } else {
                    idMap[t.id] = t.id
                    out.tracks.append(t); byId[t.id] = out.tracks.count - 1
                    if let h = t.contentHash { byHash[h] = out.tracks.count - 1 }
                    added += 1
                }
            }
            // loops, playlists, smart playlists, analyses, achievements: union, ids kept, mapped to the kept song
            let loopIds = Set(out.loops.map(\.id))
            for var l in b.loops where !loopIds.contains(l.id) { l.trackId = idMap[l.trackId] ?? l.trackId; out.loops.append(l) }
            for p in b.playlists {
                var q = p; q.trackIds = p.trackIds.map { idMap[$0] ?? $0 }
                if let m = p.mix { q.mix?.given = m.given.map { idMap[$0] ?? $0 }; q.mix?.removed = Set(m.removed.map { idMap[$0] ?? $0 }) }
                if let i = out.playlists.firstIndex(where: { $0.id == p.id }) {
                    let fav = out.playlists[i].favoritedAt ?? q.favoritedAt   // a favourite on either side stays a favourite
                    if p.updatedAt > out.playlists[i].updatedAt { out.playlists[i] = q }
                    out.playlists[i].favoritedAt = fav
                }
                else { out.playlists.append(q) }
            }
            for p in b.smartPlaylists where !out.smartPlaylists.contains(where: { $0.id == p.id }) { out.smartPlaylists.append(p) }
            for a in b.analyses {
                let id = idMap[a.trackId] ?? a.trackId
                if !out.analyses.contains(where: { $0.trackId == id }) { var x = a; x.trackId = id; out.analyses.append(x) }
            }
            for (k, v) in b.milestones { out.milestones[k] = min(out.milestones[k] ?? v, v) }
            for (k, v) in b.replays where (out.replays[k]?.listens ?? -1) < v.listens { out.replays[k] = v.mapped(idMap) }
            out.rotation.excludedTrackIds.formUnion(b.rotation.excludedTrackIds.map { idMap[$0] ?? $0 })
            for f in b.folders where !out.folders.contains(where: { $0.id == f.id }) { out.folders.append(f) }
            for r in b.recognitions where !out.recognitions.contains(where: { $0.id == r.id }) {
                var x = r; x.linkedTrackId = r.linkedTrackId.map { idMap[$0] ?? $0 }; out.recognitions.append(x)
            }
            out.recognitions.sort { $0.recognizedAt > $1.recognizedAt }
            out.mixPreferences.excludedTrackIds.formUnion(b.mixPreferences.excludedTrackIds.map { idMap[$0] ?? $0 })
            out.mixPreferences.excludedArtistKeys.formUnion(b.mixPreferences.excludedArtistKeys)
            for (k, v) in b.mixPreferences.states where out.mixPreferences.states[k] == nil { out.mixPreferences.states[k] = v }
            for f in b.followedArtists where !out.followedArtists.contains(where: { $0.key == f.key }) { out.followedArtists.append(f) }
            for f in b.favoriteAlbums where !out.favoriteAlbums.contains(where: { $0.key == f.key }) { out.favoriteAlbums.append(f) }
            for f in b.favoriteArtists where !out.favoriteArtists.contains(where: { $0.key == f.key }) { out.favoriteArtists.append(f) }
            if restoreSettings { out.settings = b.settings }
            // a profile without a name gets the backup's
            else if out.settings.profileName == nil { out.settings.profileName = b.settings.profileName }
            out.historyClearedAt = current.historyClearedAt
        }
        // files: audio for songs taken from the backup and not already here; artwork for songs from the backup
        var withoutAudio = 0
        let kept = Set(out.tracks.map(\.id))
        for t in b.tracks {
            guard let id = idMap[t.id], kept.contains(id), let i = out.tracks.firstIndex(where: { $0.id == id }) else { continue }
            let here = out.tracks[i]
            if here.isFromFolder { continue }
            if !musicFileExists(here.fileName) {
                if s.audioTrackIds.contains(t.id) { audio.append(t.fileName); out.tracks[i].fileName = t.fileName } else { withoutAudio += 1 }
            }
            if t.hasArtwork && (mode == .replace || id == t.id) { art.append(t.id) }
        }
        let here = Set(current.playlists.compactMap(\.artworkId))
        art += Set(out.playlists.compactMap(\.artworkId)).subtracting(here).intersection(b.playlists.compactMap(\.artworkId))
        // history: union by listen id
        var history = mode == .replace ? [] : currentHistory
        var seen = Set(history.map(\.id))
        for r in s.history where !seen.contains(r.id) {
            var x = r
            if let l = r.localTrackId { x.localTrackId = idMap[l] ?? l }
            history.append(x); seen.insert(r.id)
        }
        history.sort { $0.startedAt < $1.startedAt }
        out.schemaVersion = LibrarySnapshot.currentSchema
        return Plan(snapshot: out, history: history, audioToRestore: audio, photo: s.hasPhoto && (mode == .replace || restoreSettings || !hasPhoto), artworkToRestore: art, removedTrackIds: removed,
                    added: added, updated: updated, duplicatesSkipped: dups, withoutAudio: withoutAudio)
    }

    /// One song from here and from the backup: keeps the higher counts, favourites from either side,
    /// and the backup's edits for fields this copy never edited.
    static func combine(here: Track, backup: Track) -> Track {
        var t = here
        t.playCount = max(here.playCount, backup.playCount)
        t.skipCount = max(here.skipCount, backup.skipCount)
        if backup.favorite && !here.favorite { t.favorite = true; t.favoritedAt = backup.favoritedAt }
        if here.rating == 0 { t.rating = backup.rating }
        if let b = backup.lastPlayedAt, (here.lastPlayedAt ?? .distantPast) < b { t.lastPlayedAt = b }
        if here.originalTags == nil, backup.originalTags != nil {
            t.apply(backup.tagSnapshot); t.originalTags = backup.originalTags
            t.libraryOnlyFields = backup.libraryOnlyFields
        }
        if here.userLyrics == nil { t.userLyrics = backup.userLyrics; t.userLyricsSource = backup.userLyricsSource }
        if here.selectedLoopId == nil { t.selectedLoopId = backup.selectedLoopId }
        if here.manualGainDb == nil { t.manualGainDb = backup.manualGainDb }
        if here.primaryArtist == nil { t.primaryArtist = backup.primaryArtist }
        if here.catalogue == nil { t.catalogue = backup.catalogue }
        if here.dates.isEmpty { t.dates = backup.dates }
        else if here.provenance["originalDate"] != Track.manual, backup.provenance["originalDate"] == Track.manual { t.dates.original = backup.dates.original; t.provenance["originalDate"] = Track.manual }
        for (k, v) in backup.provenance where t.provenance[k] == nil { t.provenance[k] = v }
        if backup.unloopable && !here.unloopable { t.unloopable = true }   // a "Never Loop" choice is kept
        return t
    }

    /// Extracts the files a plan needs into `staging` (checked against the manifest) — nothing in the
    /// library is touched until every file is in place.
    public static func stage(_ url: URL, plan: Plan, manifest: Manifest, staging: URL, isCancelled: () -> Bool = { false },
                             progress: (Progress) -> Void = { _ in }) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging.appendingPathComponent("Music"), withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.appendingPathComponent("Artwork"), withIntermediateDirectories: true)
        let zip = try StreamingZip.Reader(url: url)
        let sums = Dictionary(manifest.files.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a })
        let jobs = plan.audioToRestore.map { ("audio/\($0)", staging.appendingPathComponent("Music").appendingPathComponent($0)) }
            + plan.artworkToRestore.map { ("artwork/\($0.uuidString).img", staging.appendingPathComponent("Artwork").appendingPathComponent("\($0.uuidString).img")) }
            + (plan.photo ? [(photoPath, staging.appendingPathComponent("photo.jpg"))] : [])
        let total = jobs.reduce(UInt64(0)) { $0 + (zip.entries[$1.0]?.size ?? 0) }
        var done: UInt64 = 0
        for (path, dest) in jobs {
            guard zip.entries[path] != nil else { continue }
            let base = done
            let h = try zip.extract(path, to: dest, isCancelled: isCancelled) { progress(Progress(done: base + $0, total: total, step: path.hasPrefix("audio") ? "audio" : "artwork")) }
            guard h == sums[path] else { throw BackupError("\(path) does not match its checksum; nothing was restored.") }
            done += zip.entries[path]?.size ?? 0
        }
    }
}
