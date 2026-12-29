import Foundation

/// Turns the user's library into named values and back. Everything that can change on its own has its own
/// name, so that changes to different things on two iPhones never compete:
///
///     setting/<name>            one setting (only when it differs from the default)
///     profile/photo             the profile picture's digest
///     song/<song>               what the song is (identity, file information, catalogue)
///     song/<song>/<attribute>   favourite, rating, lyrics, chosen loop, artwork, one edited tag…
///     playlist/<id> smart/<id> loop/<id> follow/<artist> milestone/<id> recognition/<id>
///     rotation/<song> mix/…     what was taken out of Rotation and the mixes
///     artist/<key>              downloaded artist information
///     history/cleared           listens up to this moment were deleted
///
/// `<song>` is "h" + the fingerprint of the audio file, or "t" + a digest of title, artist, album and length.
enum SyncValues {
    /// Settings that belong to one iPhone: sign-ins, permissions to go online, and the player's present mode.
    static let localSettings: Set<String> = ["batterySaver", "shuffle", "repeatMode", "lastFmEnabled", "listenBrainzEnabled", "onlineLyrics", "onlineArtwork", "onlineMetadata",
                                             "onlineDiscovery", "artistInfoAutoDownload", "artistInfoForNewArtists", "accentFromArtwork",
                                             "monitorReleases", "notifyReleases", "autoAddToAppleMusic"]

    static func json<T: Encodable>(_ v: T) -> String { (try? JSONEncoder.seemless.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
    static func value<T: Decodable>(_ s: String?, _ t: T.Type = T.self) -> T? { s.flatMap { try? JSONDecoder.seemless.decode(T.self, from: Data($0.utf8)) } }
    static func digest(_ s: String) -> String { var d = StreamingZip.Digest(); d.update(Data(s.utf8)); return String(d.sha256Hex().prefix(24)) }

    struct PlaylistValue: Codable { var name: String; var details: String?; var songs: [String]; var createdAt: Date; var updatedAt: Date; var favoritedAt: Date?; var picture: String?; var mix: LinkValue? }
    /// A playlist that follows a mix.
    struct LinkValue: Codable { var id: String; var given: [String]; var removed: [String] }
    struct LoopValue: Codable { var song: String; var loop: SavedLoop }
    struct ArtValue: Codable { var picture: String?; var chosen: Bool }
    struct LyricsValue: Codable { var text: String; var source: LyricsSourceType? }
    struct MixValue: Codable { var title: String?; var removed: Bool }
    struct RecognitionValue: Codable { var record: RecognitionRecord; var song: String? }

    static let noId = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    static func songKey(_ t: Track) -> String {
        if let h = t.contentHash { return "h" + h.filter { $0 != "/" } }
        return "t" + digest([TextKey.title(t.title), TextKey.artist(t.artist) ?? "", TextKey.fold(t.album ?? ""), "\(t.durationMs / 1000)"].joined(separator: "|"))
    }

    /// What the song is, without what the user did with it on this iPhone.
    static func identity(_ track: Track) -> Track {
        var t = track
        t.id = noId; t.fileName = ""; t.folderId = nil; t.relativePath = nil
        t.lastPlayedAt = nil; t.playCount = 0; t.skipCount = 0; t.selectedLoopId = nil; t.favorite = false; t.favoritedAt = nil; t.disliked = false; t.rating = 0
        t.unloopable = false; t.userLyrics = nil; t.userLyricsSource = nil; t.lyrics = nil; t.loudness = nil; t.manualGainDb = 0; t.mixAnalysis = nil
        t.primaryArtist = nil; t.hasArtwork = false; t.artworkEdited = false; t.tagsWrittenToFile = false; t.originalTags = nil; t.libraryOnlyFields = []; t.tagReader = 0
        return t
    }

    // MARK: a song's own attributes

    struct Attribute { let name: String; let get: (Track) -> String?; let set: (inout Track, String?) -> Void }

    /// nil = as it is by default; setting nil puts the default back.
    static let attributes: [Attribute] = [
        .init(name: "favorite", get: { $0.favorite ? json($0.favoritedAt) : nil }, set: { $0.favorite = $1 != nil; $0.favoritedAt = value($1, Date?.self) ?? nil }),
        .init(name: "disliked", get: { $0.disliked ? "true" : nil }, set: { $0.disliked = $1 != nil }),
        .init(name: "rating", get: { $0.rating != 0 ? json($0.rating) : nil }, set: { $0.rating = value($1, Int.self) ?? 0 }),
        .init(name: "unloopable", get: { $0.unloopable ? "true" : nil }, set: { $0.unloopable = $1 != nil }),
        .init(name: "gain", get: { $0.manualGainDb != 0 ? json($0.manualGainDb) : nil }, set: { $0.manualGainDb = value($1, Double.self) ?? 0 }),
        .init(name: "lyrics", get: { t in t.userLyrics.map { json(LyricsValue(text: $0, source: t.userLyricsSource)) } },
              set: { let l = value($1, LyricsValue.self); $0.userLyrics = l?.text; $0.userLyricsSource = l?.source }),
        .init(name: "loop", get: { $0.selectedLoopId.map { json($0) } }, set: { $0.selectedLoopId = value($1, UUID.self) }),
        .init(name: "primaryArtist", get: { $0.primaryArtist.map { json($0) } }, set: { $0.primaryArtist = value($1, String.self) }),
        .init(name: "originalDate", get: { $0.provenance["originalDate"] == Track.manual ? json($0.dates.original ?? "") : nil },
              set: { if let s = value($1, String.self) { $0.setOriginalDate(s) } else { $0.provenance["originalDate"] = nil } }),
    ] + TagField.allCases.map { f in
        .init(name: "tag-\(f.rawValue)", get: { $0.editedByUser(f) ? json($0.tagText(f) ?? "") : nil }, set: { t, s in
            if let s = value(s, String.self) {
                if t.originalTags == nil { t.originalTags = t.tagSnapshot }
                t.setTagText(f, s.isEmpty && f != .title ? nil : s)
                t.provenance[f.rawValue] = Track.manual
                if !t.libraryOnlyFields.contains(f.rawValue) { t.libraryOnlyFields.append(f.rawValue) }
            } else {
                // the edit was taken back on the other iPhone
                if let o = t.originalTags { var was = t; was.apply(o); t.setTagText(f, was.tagText(f)) }
                t.provenance[f.rawValue] = nil; t.libraryOnlyFields.removeAll { $0 == f.rawValue }
            }
        })
    }
    static let attributeByName = Dictionary(uniqueKeysWithValues: attributes.map { ($0.name, $0) })

    // MARK: settings

    static func settings(_ s: PlayerSettings) -> [String: JSONValue] {
        guard let d = try? JSONEncoder.seemless.encode(s), case .object(let o)? = try? JSONDecoder.seemless.decode(JSONValue.self, from: d) else { return [:] }
        return o.filter { !localSettings.contains($0.key) }
    }
    static let defaults = settings(PlayerSettings())
    static func apply(_ changes: [String: JSONValue?], to s: PlayerSettings) -> PlayerSettings {
        guard !changes.isEmpty, let d = try? JSONEncoder.seemless.encode(s), case .object(var o)? = try? JSONDecoder.seemless.decode(JSONValue.self, from: d) else { return s }
        for (k, v) in changes where !localSettings.contains(k) { o[k] = v ?? defaults[k] }
        return (try? JSONDecoder.seemless.decode(PlayerSettings.self, from: JSONEncoder.seemless.encode(JSONValue.object(o)))) ?? s
    }

    // MARK: everything

    /// Every value of the library, by name. `key` gives a track id's song name.
    static func all(_ s: SyncState, ledger: SyncLedger, key: (UUID) -> String?) -> [String: String] {
        var out: [String: String] = [:]
        let snap = s.snapshot
        func picture(_ id: UUID) -> String? { ledger.pending[id.uuidString] ?? s.pictures[id] }
        for (k, v) in settings(snap.settings) where v != defaults[k] { out["setting/\(k)"] = json(v) }
        if !snap.mixPreferences.enabled { out["mix/enabled"] = "false" }
        if let p = ledger.pending["photo"] ?? s.photo { out["profile/photo"] = json(p) }
        for t in snap.tracks {
            guard let k = key(t.id) else { continue }
            out["song/\(k)"] = json(identity(t))
            for a in attributes { if let v = a.get(t) { out["song/\(k)/\(a.name)"] = v } }
            if t.artworkEdited || (t.hasArtwork && picture(t.id) != nil) { out["song/\(k)/artwork"] = json(ArtValue(picture: t.hasArtwork ? picture(t.id) : nil, chosen: t.artworkEdited)) }
        }
        for p in snap.playlists {
            out["playlist/\(p.id.uuidString)"] = json(PlaylistValue(name: p.name, details: p.details, songs: p.trackIds.compactMap(key), createdAt: p.createdAt, updatedAt: p.updatedAt,
                                                                    favoritedAt: p.favoritedAt, picture: p.artworkId.flatMap(picture),
                                                                    mix: p.mix.map { LinkValue(id: $0.id, given: $0.given.compactMap(key), removed: $0.removed.compactMap(key).sorted()) }))
        }
        for p in snap.smartPlaylists { out["smart/\(p.id)"] = json(p) }
        for l in snap.loops {
            guard let k = key(l.trackId) else { continue }
            var x = l; x.trackId = noId; x.lastUsedAt = nil; x.passCount = 0
            out["loop/\(l.id.uuidString)"] = json(LoopValue(song: k, loop: x))
        }
        for a in snap.followedArtists { out["follow/\(a.key)"] = json(a) }
        for (k, d) in snap.milestones { out["milestone/\(k)"] = json(d) }
        for r in snap.recognitions { var x = r; x.linkedTrackId = nil; out["recognition/\(r.id.uuidString)"] = json(RecognitionValue(record: x, song: r.linkedTrackId.flatMap(key))) }
        for id in snap.rotation.excludedTrackIds { if let k = key(id) { out["rotation/\(k)"] = "true" } }
        for id in snap.mixPreferences.excludedTrackIds { if let k = key(id) { out["mix/song/\(k)"] = "true" } }
        for a in snap.mixPreferences.excludedArtistKeys { out["mix/artist/\(a)"] = "true" }
        for (k, v) in snap.mixPreferences.states where v.customTitle != nil || v.removed { out["mix/state/\(k)"] = json(MixValue(title: v.customTitle, removed: v.removed)) }
        for (k, p) in s.artistInfo.profiles { out["artist/\(k)"] = json(p) }
        if let c = snap.historyClearedAt { out["history/cleared"] = json(c) }
        return out
    }

    /// Changes made on both sides since `base`: the newer order, without what the other side removed, plus what it added.
    static func merge(base: [String], newer: [String], older: [String]) -> [String] {
        func counts(_ l: [String]) -> [String: Int] { l.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
        let b = counts(base), o = counts(older)
        var removed = b.reduce(into: [String: Int]()) { $0[$1.key] = max(0, $1.value - (o[$1.key] ?? 0)) }
        var out = newer.filter { k in if let n = removed[k], n > 0 { removed[k] = n - 1; return false }; return true }
        var known = b
        for k in older {
            if let n = known[k], n > 0 { known[k] = n - 1; continue }     // was there before
            if !newer.contains(k) || base.contains(k) { out.append(k) }   // both added it: once is enough
        }
        return out
    }

    /// Words for a conflict in the list the user can read.
    static func describe(_ key: String, _ value: String?, _ snap: LibrarySnapshot, _ track: (String) -> Track?) -> String {
        let p = key.split(separator: "/", maxSplits: 2).map(String.init)
        switch p.first {
        case "playlist": return "The playlist “\(self.value(value, PlaylistValue.self)?.name ?? snap.playlists.first { $0.id.uuidString == p.last }?.name ?? "")”"
        case "setting": return "A setting (\(p.last ?? ""))"
        case "song": return "“\(track(p.count > 1 ? p[1] : "")?.title ?? "A song")” (\((p.count > 2 ? p[2] : "information").replacingOccurrences(of: "tag-", with: "")))"
        case "loop": return "A saved loop"
        case "smart": return "A smart playlist"
        case "profile": return "The profile picture"
        default: return "A choice"
        }
    }
}

extension Track {
    func tagText(_ f: TagField) -> String? {
        switch f {
        case .title: return title; case .artist: return artist; case .album: return album; case .albumArtist: return albumArtist; case .genre: return Genres.join(allGenres)
        case .year: return year.map(String.init); case .track: return trackNumber.map(String.init); case .disc: return discNumber.map(String.init); case .composer: return composer
        }
    }
    mutating func setTagText(_ f: TagField, _ s: String?) {
        switch f {
        case .title: title = s ?? title; case .artist: artist = s; case .album: album = s; case .albumArtist: albumArtist = s; case .genre: setGenres(Genres.split(s))
        case .year: year = s.flatMap { Int($0) }; case .track: trackNumber = s.flatMap { Int($0) }; case .disc: discNumber = s.flatMap { Int($0) }; case .composer: composer = s
        }
    }
}
