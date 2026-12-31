import Foundation

/// An audio file imported into Seemless (copied into the app's own storage, so it stays available).
public struct Track: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// File name inside the library folder.
    public var fileName: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var genre: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var durationMs: Int64
    /// Codec as shown to the user (e.g. "FLAC", "MP3").
    public var format: String
    public var sampleRate: Int
    public var channels: Int
    public var bitDepth: Int?
    public var fileSize: Int64
    public var hasArtwork: Bool
    public var addedAt: Date
    public var lastPlayedAt: Date?
    public var playCount: Int
    /// The saved loop the user chose for this track (nil: the best detected loop, if enabled).
    public var selectedLoopId: UUID?
    /// Lyrics embedded in the file, read at import (nil when the file has none).
    public var lyrics: String?

    // MARK: schema 2
    public var favorite: Bool = false
    public var disliked: Bool = false
    /// 0 (none) to 5 stars.
    /// No longer shown or set. Kept so that older libraries, backups and synced phones still read each other.
    public var rating: Int = 0
    public var skipCount: Int = 0
    /// Always play to the end (never loop), like Android's "unloopable".
    public var unloopable: Bool = false
    /// When the user marked the file as broken (it skips, crackles or stops); nil: it is fine.
    public var brokenAt: Date?
    public var broken: Bool { brokenAt != nil }
    /// Lyrics the user imported (.lrc/.txt) or downloaded with permission; preferred over `lyrics` by priority.
    public var userLyrics: String?
    public var userLyricsSource: LyricsSourceType?
    /// Loudness measured on this device (nil: not measured yet).
    public var loudness: LoudnessResult?
    /// The user's own gain correction for this track, dB.
    public var manualGainDb: Double = 0
    public var mixAnalysis: MixAnalysis?
    /// Location-independent fingerprint (loop export/import).
    public var contentHash: String?
    /// Tag values before the first edit, so edits can be reverted.
    public var originalTags: TagSnapshot?
    /// The file itself was rewritten with the edited tags (FLAC/MP3); otherwise edits live in the library only.
    public var tagsWrittenToFile: Bool = false

    // MARK: schema 3
    public var composer: String?
    /// When the song was last made a favourite (nil for favourites from before schema 3).
    public var favoritedAt: Date?
    /// Songs played from a user-chosen music folder are not copied: folder + path inside it.
    public var folderId: UUID?
    public var relativePath: String?
    /// The user replaced the artwork (kept even when the file could not be rewritten).
    public var artworkEdited: Bool = false
    /// Which fields of this track the user changed in Seemless only (not in the file).
    public var libraryOnlyFields: [String] = []
    /// The artist an album is listed under, when the credit names several (set by the user or from
    /// structured metadata). Nil = worked out from the credit (see `PrimaryArtist`).
    public var primaryArtist: String?
    /// Where enriched fields came from: field name → source (e.g. "album": "MusicBrainz").
    public var provenance: [String: String] = [:]
    /// What the song is in the online catalogue (saved by the user from the Metadata Fetcher).
    public var catalogue: CatalogueInfo?
    /// Where the file was downloaded from (nil: not downloaded in Seemless).
    public var download: DownloadOrigin?
    /// The file's or catalogue's further genres; `genre` is the first (see `allGenres`).
    public var moreGenres: [String] = []
    /// Original release, this edition's release, recording and reissue, each only when a source names it.
    public var dates = SongDates()
    public var trackTotal: Int?
    public var discTotal: Int?
    /// Which version of the tag reader has read the file (see `TagRefresh`).
    public var tagReader: Int = 0
    /// When Auto Fix Tags found the song in the catalogue and put its tags right (see `TagRepair`): not asked for again.
    public var tagsFixedAt: Date?
    /// When Auto Fix Tags last looked for it in vain.
    public var tagsUnknownAt: Date?

    /// Bits per second (from size and length; approximate for files with large tags).
    public var bitrate: Int? { durationMs > 0 ? Int(fileSize * 8000 / durationMs) : nil }
    public var isFromFolder: Bool { folderId != nil }

    public init(id: UUID = UUID(), fileName: String, title: String, artist: String? = nil, album: String? = nil,
                albumArtist: String? = nil, genre: String? = nil, trackNumber: Int? = nil, discNumber: Int? = nil,
                year: Int? = nil, durationMs: Int64, format: String, sampleRate: Int, channels: Int, bitDepth: Int? = nil,
                fileSize: Int64, hasArtwork: Bool = false, addedAt: Date = Date()) {
        self.id = id; self.fileName = fileName; self.title = title; self.artist = artist; self.album = album
        self.albumArtist = albumArtist; self.genre = genre; self.trackNumber = trackNumber; self.discNumber = discNumber
        self.year = year; self.durationMs = durationMs; self.format = format; self.sampleRate = sampleRate
        self.channels = channels; self.bitDepth = bitDepth; self.fileSize = fileSize; self.hasArtwork = hasArtwork
        self.addedAt = addedAt; self.playCount = 0
    }

    enum CodingKeys: String, CodingKey {
        case id, fileName, title, artist, album, albumArtist, genre, trackNumber, discNumber, year, durationMs, format, sampleRate, channels
        case bitDepth, fileSize, hasArtwork, addedAt, lastPlayedAt, playCount, selectedLoopId, lyrics
        case favorite, disliked, rating, skipCount, unloopable, brokenAt, userLyrics, userLyricsSource, loudness, manualGainDb, mixAnalysis, contentHash
        case originalTags, tagsWrittenToFile
        case composer, favoritedAt, folderId, relativePath, artworkEdited, libraryOnlyFields, primaryArtist, provenance, catalogue, download
        case moreGenres, dates, trackTotal, discTotal, tagReader, tagsFixedAt, tagsUnknownAt
    }

    /// Schema 1 documents lack the schema 2 fields: they get their defaults (see LibraryMigration).
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); fileName = try c.decode(String.self, forKey: .fileName); title = try c.decode(String.self, forKey: .title)
        artist = try c.decodeIfPresent(String.self, forKey: .artist); album = try c.decodeIfPresent(String.self, forKey: .album)
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist); genre = try c.decodeIfPresent(String.self, forKey: .genre)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber); discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        year = try c.decodeIfPresent(Int.self, forKey: .year); durationMs = try c.decode(Int64.self, forKey: .durationMs)
        format = try c.decode(String.self, forKey: .format); sampleRate = try c.decode(Int.self, forKey: .sampleRate); channels = try c.decode(Int.self, forKey: .channels)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth); fileSize = try c.decode(Int64.self, forKey: .fileSize)
        hasArtwork = try c.decodeIfPresent(Bool.self, forKey: .hasArtwork) ?? false; addedAt = try c.decode(Date.self, forKey: .addedAt)
        lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt); playCount = try c.decodeIfPresent(Int.self, forKey: .playCount) ?? 0
        selectedLoopId = try c.decodeIfPresent(UUID.self, forKey: .selectedLoopId); lyrics = try c.decodeIfPresent(String.self, forKey: .lyrics)
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false; disliked = try c.decodeIfPresent(Bool.self, forKey: .disliked) ?? false
        rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0; skipCount = try c.decodeIfPresent(Int.self, forKey: .skipCount) ?? 0
        brokenAt = try? c.decodeIfPresent(Date.self, forKey: .brokenAt)
        unloopable = try c.decodeIfPresent(Bool.self, forKey: .unloopable) ?? false; userLyrics = try c.decodeIfPresent(String.self, forKey: .userLyrics)
        userLyricsSource = try? c.decodeIfPresent(LyricsSourceType.self, forKey: .userLyricsSource)
        loudness = try? c.decodeIfPresent(LoudnessResult.self, forKey: .loudness); manualGainDb = try c.decodeIfPresent(Double.self, forKey: .manualGainDb) ?? 0
        mixAnalysis = try? c.decodeIfPresent(MixAnalysis.self, forKey: .mixAnalysis); contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        originalTags = try? c.decodeIfPresent(TagSnapshot.self, forKey: .originalTags)
        tagsWrittenToFile = try c.decodeIfPresent(Bool.self, forKey: .tagsWrittenToFile) ?? false
        composer = try c.decodeIfPresent(String.self, forKey: .composer)
        favoritedAt = try c.decodeIfPresent(Date.self, forKey: .favoritedAt)
        folderId = try c.decodeIfPresent(UUID.self, forKey: .folderId)
        relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath)
        artworkEdited = try c.decodeIfPresent(Bool.self, forKey: .artworkEdited) ?? false
        libraryOnlyFields = try c.decodeIfPresent([String].self, forKey: .libraryOnlyFields) ?? []
        primaryArtist = try c.decodeIfPresent(String.self, forKey: .primaryArtist)
        provenance = try c.decodeIfPresent([String: String].self, forKey: .provenance) ?? [:]
        catalogue = (try? c.decodeIfPresent(CatalogueInfo.self, forKey: .catalogue)) ?? nil
        download = (try? c.decodeIfPresent(DownloadOrigin.self, forKey: .download)) ?? nil
        moreGenres = try c.decodeIfPresent([String].self, forKey: .moreGenres) ?? []
        dates = (try? c.decodeIfPresent(SongDates.self, forKey: .dates)) ?? SongDates()
        trackTotal = try c.decodeIfPresent(Int.self, forKey: .trackTotal); discTotal = try c.decodeIfPresent(Int.self, forKey: .discTotal)
        tagReader = try c.decodeIfPresent(Int.self, forKey: .tagReader) ?? 0
        tagsFixedAt = try? c.decodeIfPresent(Date.self, forKey: .tagsFixedAt); tagsUnknownAt = try? c.decodeIfPresent(Date.self, forKey: .tagsUnknownAt)
    }

    public var displayArtist: String { artist?.isEmpty == false ? artist! : "Unknown Artist" }

    /// Current tag values.
    public var tagSnapshot: TagSnapshot {
        TagSnapshot(title: title, artist: artist, album: album, albumArtist: albumArtist, genre: Genres.join(allGenres), year: year, trackNumber: trackNumber, discNumber: discNumber, composer: composer)
    }
    public mutating func apply(_ t: TagSnapshot) {
        title = t.title; artist = t.artist; album = t.album; albumArtist = t.albumArtist; setGenres(Genres.split(t.genre)); year = t.year; trackNumber = t.trackNumber; discNumber = t.discNumber
        composer = t.composer
    }
    /// Lyrics in priority order: imported/downloaded lyrics, then lyrics embedded in the file.
    public var effectiveLyrics: String? { userLyrics ?? lyrics }
    public var loopState: LoopState { unloopable ? .unloopable : .awaiting }
    public var displayAlbum: String { album?.isEmpty == false ? album! : "Unknown Album" }
}

/// A loop the user saved (from a detected candidate or set by hand). A track can have several.
public struct SavedLoop: Codable, Identifiable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable { case manual, detected }
    public var id: UUID
    public var trackId: UUID
    public var name: String?
    public var startFrame: Int64
    public var endFrame: Int64
    public var sampleRate: Int
    public var crossfadeMs: Int
    public var correlation: Double
    public var origin: Origin
    public var createdAt: Date
    /// Track details kept with the loop, so it can be identified even if the file is gone.
    public var trackTitle: String
    public var trackArtist: String?
    /// Last time this loop played, and how many passes of it were heard (recorded from schema 3 on).
    public var lastUsedAt: Date?
    public var passCount: Int = 0

    enum CodingKeys: String, CodingKey { case id, trackId, name, startFrame, endFrame, sampleRate, crossfadeMs, correlation, origin, createdAt, trackTitle, trackArtist, lastUsedAt, passCount }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); trackId = try c.decode(UUID.self, forKey: .trackId); name = try c.decodeIfPresent(String.self, forKey: .name)
        startFrame = try c.decode(Int64.self, forKey: .startFrame); endFrame = try c.decode(Int64.self, forKey: .endFrame); sampleRate = try c.decode(Int.self, forKey: .sampleRate)
        crossfadeMs = try c.decode(Int.self, forKey: .crossfadeMs); correlation = try c.decode(Double.self, forKey: .correlation); origin = try c.decode(Origin.self, forKey: .origin)
        createdAt = try c.decode(Date.self, forKey: .createdAt); trackTitle = try c.decode(String.self, forKey: .trackTitle); trackArtist = try c.decodeIfPresent(String.self, forKey: .trackArtist)
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt); passCount = try c.decodeIfPresent(Int.self, forKey: .passCount) ?? 0
    }

    public init(id: UUID = UUID(), trackId: UUID, name: String? = nil, startFrame: Int64, endFrame: Int64, sampleRate: Int,
                crossfadeMs: Int, correlation: Double, origin: Origin, createdAt: Date = Date(), trackTitle: String, trackArtist: String?) {
        self.id = id; self.trackId = trackId; self.name = name; self.startFrame = startFrame; self.endFrame = endFrame
        self.sampleRate = sampleRate; self.crossfadeMs = crossfadeMs; self.correlation = correlation; self.origin = origin
        self.createdAt = createdAt; self.trackTitle = trackTitle; self.trackArtist = trackArtist
    }

    public var startMs: Int64 { startFrame * 1000 / Int64(sampleRate) }
    public var endMs: Int64 { endFrame * 1000 / Int64(sampleRate) }
    public var displayName: String { name?.isEmpty == false ? name! : "Loop \(formatTime(startMs))–\(formatTime(endMs))" }

    /// Validates boundaries against a track length (frames at `sampleRate`).
    public static func validate(startFrame: Int64, endFrame: Int64, sampleRate: Int, totalFrames: Int64) -> String? {
        if startFrame < 0 { return "The loop starts before the beginning of the song." }
        if endFrame <= startFrame { return "The loop end must come after its start." }
        if totalFrames > 0 && endFrame > totalFrames { return "The loop ends after the end of the song." }
        if endFrame - startFrame < Int64(sampleRate) / 10 { return "The loop must be at least 0.1 s long." }
        return nil
    }
}

/// The stored result of analysing one track.
public struct AnalysisRecord: Codable, Equatable, Sendable {
    public var trackId: UUID
    public var algorithmVersion: Int
    public var fileSize: Int64
    public var analyzedAt: Date
    public var result: LoopAnalysisResult

    public init(trackId: UUID, fileSize: Int64, result: LoopAnalysisResult, analyzedAt: Date = Date()) {
        self.trackId = trackId; self.algorithmVersion = result.algorithmVersion; self.fileSize = fileSize
        self.analyzedAt = analyzedAt; self.result = result
    }

    public var isCurrent: Bool { algorithmVersion >= loopAlgorithmVersion }
}

extension LoopAnalysisResult: Equatable {
    public static func == (a: LoopAnalysisResult, b: LoopAnalysisResult) -> Bool {
        a.outcome == b.outcome && a.candidates == b.candidates && a.totalFrames == b.totalFrames && a.waveform == b.waveform
    }
}

public struct PlayerSettings: Codable, Equatable, Sendable {
    /// Loop playback on (repeat the song's loop) or off (play songs normally).
    public var loopPlayback: Bool = true
    /// Use the best detected loop when the user has not chosen one.
    public var useDetectedLoopByDefault: Bool = true
    /// Analyse a song for loops when it starts playing and has no result yet.
    public var analyzeOnPlay: Bool = true
    /// The intro plays once before the loop starts (off: playback starts at loop start A).
    public var playIntroOnce: Bool = true
    /// Overrides every loop's crossfade (nil: the length recommended for each seam).
    public var crossfadeOverrideMs: Int?

    // MARK: schema 2 (Android AppSettings equivalents, same defaults)
    public var repeatMode: RepeatMode = .off
    public var shuffle: Bool = false
    public var shuffleSettings = ShuffleSettings()
    public var gapless: Bool = true
    public var normalizationEnabled: Bool = true
    public var normalizationMode: GainMode = .track
    public var normalizationTargetLufs: Double = LoudnessNormalization.targetLufs
    public var eqEnabled: Bool = false
    public var eqProfile: EqProfile = .flat
    public var eqCustomPresets: [EqProfile] = []
    public var autoMix = MixPreferences.androidDefaults
    public var theme: AppTheme = .classic
    public var themeMode: ThemeMode = .system
    /// Accent colour, 0xRRGGBB.
    public var accentColor: Int = 0xFA2D48
    public var accentFromArtwork: Bool = false
    public var customBackground: Int = 0x141A22
    public var visualizer: Bool = false
    public var visualizerStyle: VisualizerStyle = .bars
    public var historyEnabled: Bool = true
    public var homeItems: [HomeItem] = HomeItem.defaults
    /// How each section's tile looks (key: `HomeItem.rawValue`), where the user changed it.
    public var libraryTiles: [String: LibraryTile] = [:]
    /// The Library page was given its tiles. Once, and only where the sections were still the first ones of an older version.
    public var libraryArranged: Bool = true
    /// Online lyrics lookups (LRCLIB) need this permission; nothing is sent without it.
    public var onlineLyrics: Bool = false
    /// Missing cover art from MusicBrainz / Cover Art Archive (off until the user allows it).
    public var onlineArtwork: Bool = false
    public var lastFmEnabled: Bool = false
    public var listenBrainzEnabled: Bool = false
    public var achievementNotices: Bool = true

    // MARK: schema 3
    public var accentMode: AccentMode = .seemless
    /// Sort order per library section (key: `SortSection.rawValue`).
    public var sorts: [String: SortPreference] = [:]
    /// Albums filter: all or only the favourite albums. Artists filter: all or only those with favourite songs.
    public var albumFilterFavorites: Bool = false
    public var artistFilterFavorites: Bool = false
    public var playlistFilterFavorites: Bool = false
    /// "Enable Loop Features": off = plain playback, no detection, loop controls hidden; nothing is deleted.
    public var loopFeaturesEnabled: Bool = true
    /// Online information (MusicBrainz, Apple iTunes Search, Wikidata/Wikipedia): off until the user allows it.
    public var onlineMetadata: Bool = false
    /// Download artist information in the background for artists in the library (needs `onlineMetadata`).
    public var artistInfoAutoDownload: Bool = false
    /// With automatic downloads on: also fetch an artist who newly appears in the library.
    public var artistInfoForNewArtists: Bool = true
    /// Cosmic theme: the slowly drifting starfield (stills with Reduce Motion / Low Power Mode).
    public var cosmicStarfield: Bool = true
    public var artworkAnimation: ArtworkAnimation = .subtle
    public var nowPlayingBackground: NowPlayingBackground = .artworkGradient
    /// Live Activity / Dynamic Island for the playing song (off by default: iOS already shows playback controls).
    public var liveActivity: Bool = false
    /// Playlists as a grid (default) or a list, and which kind is browsed.
    public var playlistLayout: PlaylistLayout = .grid
    public var playlistKind: PlaylistKind = .playlists
    /// Library › Favourites (songs only; favourite albums are under Albums), as a grid or a list.
    public var favoritesLayout: PlaylistLayout = .grid
    public var albumLayout: PlaylistLayout = .grid
    public var artistLayout: PlaylistLayout = .list
    /// The local profile's name on Account (no online account; the picture is a file beside the library).
    public var profileName: String? = nil
    /// New: look up catalogue releases and songs (sends only artist names). Off until the user allows it.
    public var onlineDiscovery: Bool = false
    /// Look for new releases of followed artists by itself (needs `onlineDiscovery`).
    public var monitorReleases: Bool = true
    public var notifyReleases: Bool = false
    /// Add found releases to the user's Apple Music library, through MusicKit and with the user's permission.
    public var autoAddToAppleMusic: Bool = false
    /// Everything that costs battery beyond playing music is paused (this iPhone only).
    public var batterySaver: Bool = false

    public init() {}

    public func sort(_ s: SortSection) -> SortPreference { sorts[s.rawValue] ?? s.defaultPreference }
    public mutating func setSort(_ p: SortPreference, for s: SortSection) { sorts[s.rawValue] = p }

    public func tile(_ i: HomeItem) -> LibraryTile { libraryTiles[i.rawValue] ?? i.firstTile }
    public mutating func changeTile(_ i: HomeItem, _ change: (inout LibraryTile) -> Void) { var t = tile(i); change(&t); libraryTiles[i.rawValue] = t }
    /// Puts a section where another one is; the ones between move up or down.
    public mutating func moveSection(_ i: HomeItem, to other: HomeItem) {
        guard i != other, let a = homeItems.firstIndex(of: i), let b = homeItems.firstIndex(of: other) else { return }
        homeItems.remove(at: a); homeItems.insert(i, at: b)
    }

    enum CodingKeys: String, CodingKey {
        case loopPlayback, useDetectedLoopByDefault, analyzeOnPlay, playIntroOnce, crossfadeOverrideMs
        case repeatMode, shuffle, shuffleSettings, gapless, normalizationEnabled, normalizationMode, normalizationTargetLufs, eqEnabled, eqProfile
        case eqCustomPresets, autoMix, theme, themeMode, accentColor, accentFromArtwork, customBackground, visualizer, visualizerStyle, historyEnabled
        case homeItems, libraryTiles, libraryArranged, onlineLyrics, onlineArtwork, lastFmEnabled, listenBrainzEnabled, achievementNotices
        case accentMode, sorts, albumFilterFavorites, artistFilterFavorites, playlistFilterFavorites, loopFeaturesEnabled, onlineMetadata, artistInfoAutoDownload, artistInfoForNewArtists
        case cosmicStarfield, artworkAnimation, nowPlayingBackground, liveActivity, playlistLayout, playlistKind, favoritesLayout, albumLayout, artistLayout, profileName, onlineDiscovery
        case monitorReleases, notifyReleases, autoAddToAppleMusic, batterySaver
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = PlayerSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? fallback }
        loopPlayback = v(.loopPlayback, def.loopPlayback); useDetectedLoopByDefault = v(.useDetectedLoopByDefault, def.useDetectedLoopByDefault)
        analyzeOnPlay = v(.analyzeOnPlay, def.analyzeOnPlay); playIntroOnce = v(.playIntroOnce, def.playIntroOnce)
        crossfadeOverrideMs = (try? c.decodeIfPresent(Int.self, forKey: .crossfadeOverrideMs)) ?? nil
        repeatMode = v(.repeatMode, def.repeatMode); shuffle = v(.shuffle, def.shuffle); shuffleSettings = v(.shuffleSettings, def.shuffleSettings)
        gapless = v(.gapless, def.gapless); normalizationEnabled = v(.normalizationEnabled, def.normalizationEnabled)
        normalizationMode = v(.normalizationMode, def.normalizationMode); normalizationTargetLufs = v(.normalizationTargetLufs, def.normalizationTargetLufs)
        eqEnabled = v(.eqEnabled, def.eqEnabled); eqProfile = v(.eqProfile, def.eqProfile); eqCustomPresets = v(.eqCustomPresets, def.eqCustomPresets)
        autoMix = v(.autoMix, def.autoMix); theme = v(.theme, def.theme); themeMode = v(.themeMode, def.themeMode); accentColor = v(.accentColor, def.accentColor)
        accentFromArtwork = v(.accentFromArtwork, def.accentFromArtwork); customBackground = v(.customBackground, def.customBackground)
        visualizer = v(.visualizer, def.visualizer); visualizerStyle = v(.visualizerStyle, def.visualizerStyle); historyEnabled = v(.historyEnabled, def.historyEnabled)
        homeItems = HomeItem.known((try? c.decodeIfPresent([String].self, forKey: .homeItems)) ?? nil)
        if !v(.libraryArranged, false), homeItems.filter({ $0 != .favorites }) == [.playlists, .artists, .albums, .songs] { homeItems = HomeItem.defaults }
        libraryTiles = v(.libraryTiles, [:])
        onlineLyrics = v(.onlineLyrics, def.onlineLyrics); onlineArtwork = v(.onlineArtwork, def.onlineArtwork); lastFmEnabled = v(.lastFmEnabled, def.lastFmEnabled)
        listenBrainzEnabled = v(.listenBrainzEnabled, def.listenBrainzEnabled); achievementNotices = v(.achievementNotices, def.achievementNotices)
        sorts = v(.sorts, def.sorts); albumFilterFavorites = v(.albumFilterFavorites, false); artistFilterFavorites = v(.artistFilterFavorites, false)
        playlistFilterFavorites = v(.playlistFilterFavorites, false)
        loopFeaturesEnabled = v(.loopFeaturesEnabled, true)
        onlineMetadata = v(.onlineMetadata, false); artistInfoAutoDownload = v(.artistInfoAutoDownload, false)
        artistInfoForNewArtists = v(.artistInfoForNewArtists, true)
        cosmicStarfield = v(.cosmicStarfield, true); artworkAnimation = v(.artworkAnimation, .subtle); nowPlayingBackground = v(.nowPlayingBackground, .artworkGradient)
        liveActivity = v(.liveActivity, false)
        playlistLayout = v(.playlistLayout, .grid); playlistKind = v(.playlistKind, .playlists)
        favoritesLayout = v(.favoritesLayout, .grid); albumLayout = v(.albumLayout, .grid); artistLayout = v(.artistLayout, .list)
        profileName = (try? c.decodeIfPresent(String.self, forKey: .profileName)) ?? nil
        onlineDiscovery = v(.onlineDiscovery, false)
        monitorReleases = v(.monitorReleases, true); notifyReleases = v(.notifyReleases, false); autoAddToAppleMusic = v(.autoAddToAppleMusic, false)
        batterySaver = v(.batterySaver, false)
        if let m = (try? c.decodeIfPresent(AccentMode.self, forKey: .accentMode)) ?? nil { accentMode = m }
        // schema 2 kept only "accent from artwork" and a colour: carry them over
        else if accentFromArtwork { accentMode = .nowPlaying }
        else if accentColor != 0xFA2D48 { accentMode = .custom }
    }
}

/// Tag values of a track (editing, undo, writing to files).
public struct TagSnapshot: Codable, Equatable, Sendable {
    public var title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, year: Int?, trackNumber: Int?, discNumber: Int?
    public var composer: String?
    public init(title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, year: Int?, trackNumber: Int?, discNumber: Int?, composer: String? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.albumArtist = albumArtist; self.genre = genre; self.year = year
        self.trackNumber = trackNumber; self.discNumber = discNumber; self.composer = composer
    }
    /// The edits that turn `old` into self, for TagWriter (nil = remove).
    public func edits(from old: TagSnapshot) -> [TagField: String?] {
        var e: [TagField: String?] = [:]
        if title != old.title { e[.title] = title }
        if artist != old.artist { e[.artist] = .some(artist) }
        if album != old.album { e[.album] = .some(album) }
        if albumArtist != old.albumArtist { e[.albumArtist] = .some(albumArtist) }
        if genre != old.genre { e[.genre] = .some(genre) }
        if year != old.year { e[.year] = .some(year.map(String.init)) }
        if trackNumber != old.trackNumber { e[.track] = .some(trackNumber.map(String.init)) }
        if discNumber != old.discNumber { e[.disc] = .some(discNumber.map(String.init)) }
        if composer != old.composer { e[.composer] = .some(composer) }
        return e
    }
}

/// A user playlist (ordered, duplicates allowed like Android).
public struct Playlist: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var trackIds: [UUID]
    public var createdAt: Date
    public var updatedAt: Date
    /// When the playlist was made a favourite (nil = not a favourite). Optional, so libraries and
    /// backups from before 1.2.2 decode unchanged.
    public var favoritedAt: Date?
    public var favorite: Bool { favoritedAt != nil }
    /// A picture the user chose: the id of its file in the Artwork folder (a new id for every picture).
    /// Nil = made from the songs' covers.
    public var artworkId: UUID?
    /// A few words about the playlist, written by the user.
    public var details: String?
    /// Set while the playlist follows a mix; nil for an ordinary playlist.
    public var mix: MixLink?
    public init(id: UUID = UUID(), name: String, trackIds: [UUID] = [], createdAt: Date = Date()) {
        // whole seconds: the library is stored with ISO-8601 dates, which keep no fractions
        let whole = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
        self.id = id; self.name = name; self.trackIds = trackIds; self.createdAt = whole; updatedAt = whole
    }
}

public enum AppTheme: String, Codable, CaseIterable, Sendable {
    case classic, oled, midnight, deepViolet, aurora, warmPaper, graphite, ocean, darkEmerald, roseDusk, cosmic, custom
    public var label: String {
        switch self {
        case .classic: return "Classic"; case .oled: return "OLED Black"; case .midnight: return "Midnight"; case .deepViolet: return "Deep Violet"
        case .aurora: return "Aurora"; case .warmPaper: return "Warm Paper"; case .graphite: return "Graphite"; case .ocean: return "Ocean"
        case .darkEmerald: return "Dark Emerald"; case .roseDusk: return "Rose Dusk"; case .cosmic: return "Cosmic"; case .custom: return "Custom"
        }
    }
}
/// How the Now Playing artwork moves. Every mode becomes still with Reduce Motion or Low Power Mode.
public enum ArtworkAnimation: String, Codable, CaseIterable, Sendable {
    case off, subtle, cinematic, audioReactive
    public var label: String {
        switch self { case .off: return "Off"; case .subtle: return "Subtle"; case .cinematic: return "Cinematic"; case .audioReactive: return "Beat Pulse" }
    }
    public var explanation: String {
        switch self {
        case .off: return "The artwork stays still."
        case .subtle: return "The artwork beats softly with the music and is smaller while paused."
        case .cinematic: return "A slow pan and zoom across the artwork, like a film still."
        case .audioReactive: return "The artwork beats strongly with the music and is smaller while paused."
        }
    }
    /// Modes that redraw continuously (paused when the screen is hidden, off with Reduce Motion / Low Power Mode).
    public var isContinuous: Bool { self == .cinematic || self == .audioReactive }
}

/// Background behind Now Playing.
public enum NowPlayingBackground: String, Codable, CaseIterable, Sendable {
    case staticColor, artworkGradient, animatedGradient, nebula, audioReactive, cosmic, auroraFlow
    public var label: String {
        switch self {
        case .staticColor: return "Static"; case .artworkGradient: return "Blurred Artwork"; case .animatedGradient: return "Animated Gradient"
        case .nebula: return "Nebula"; case .audioReactive: return "Audio Reactive"; case .cosmic: return "Cosmic"
        case .auroraFlow: return "Aurora Flow"
        }
    }
    public var isContinuous: Bool { self == .animatedGradient || self == .nebula || self == .audioReactive || self == .cosmic || self == .auroraFlow }
    /// What is drawn when motion has to stop (Reduce Motion, Low Power Mode): the same colours, still.
    public var stillEquivalent: NowPlayingBackground {
        switch self { case .staticColor: return .staticColor; case .cosmic: return .cosmic; default: return .artworkGradient }
    }
}

/// What a moving effect may do right now.
public struct MotionPolicy: Equatable, Sendable {
    public var reduceMotion: Bool, lowPower: Bool, visible: Bool, thermal: ThermalLevel
    public init(reduceMotion: Bool, lowPower: Bool, visible: Bool, thermal: ThermalLevel = .nominal) {
        self.reduceMotion = reduceMotion; self.lowPower = lowPower; self.visible = visible; self.thermal = thermal
    }
    /// Continuous animation runs only when visible, with neither Reduce Motion nor Low Power Mode on,
    /// and never while the device is critically hot.
    public var allowsContinuous: Bool { visible && !reduceMotion && !lowPower && thermal < .critical }
    /// Pictures per second for the cover that beats with the music (0 = still). One small movement, so Low Power Mode or a warm
    /// iPhone halve it and only both together stop it; Seemless's own Battery Saver stops it.
    public func beatRate(batterySaver: Bool) -> Double {
        guard visible, !reduceMotion, !batterySaver, thermal < .critical else { return 0 }
        let warm = thermal >= .serious
        if lowPower && warm { return 0 }
        return lowPower || warm ? 20 : 40
    }
    /// Frames per second for a continuous effect (0 = draw once, still); halved while the device is hot.
    public func frameRate(preferred: Double = 30) -> Double { allowsContinuous ? (thermal >= .serious ? preferred / 2 : preferred) : 0 }
    /// Seconds between frames for a `TimelineView` (a long interval when nothing moves).
    public func frameInterval(preferred: Double = 30) -> Double { let r = frameRate(preferred: preferred); return r > 0 ? 1 / r : 1 }
    public func artwork(_ m: ArtworkAnimation) -> ArtworkAnimation {
        if reduceMotion { return .off }
        if m.isContinuous && !allowsContinuous { return .subtle }
        return m
    }
    public func background(_ b: NowPlayingBackground) -> (mode: NowPlayingBackground, animated: Bool) {
        let animated = b.isContinuous && allowsContinuous
        return (animated || !b.isContinuous ? b : b.stillEquivalent, animated)
    }
}

public enum ThemeMode: String, Codable, CaseIterable, Sendable { case system, light, dark }

/// Where the accent colour comes from. Stored separately from the theme.
public enum AccentMode: String, Codable, CaseIterable, Sendable {
    case seemless, custom, nowPlaying, album
    public var label: String {
        switch self {
        case .seemless: return "Seemless (default)"; case .custom: return "Custom colour"
        case .nowPlaying: return "Artwork of the playing song"; case .album: return "Artwork of the album you're viewing"
        }
    }
}

/// A folder the user chose in Files; Seemless reads it through a security-scoped bookmark.
public struct MusicFolder: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Bookmark data from the document picker (opaque; refreshed when it goes stale).
    public var bookmark: Data
    /// Shown path, as far as iOS reveals it.
    public var displayPath: String
    public var addedAt: Date
    public var lastScanAt: Date?
    public var trackCount: Int
    /// Copy songs into Seemless instead of playing them from the folder.
    public var copyFiles: Bool
    public init(id: UUID = UUID(), name: String, bookmark: Data, displayPath: String, addedAt: Date = Date(), copyFiles: Bool = false) {
        self.id = id; self.name = name; self.bookmark = bookmark; self.displayPath = displayPath
        self.addedAt = Date(timeIntervalSince1970: addedAt.timeIntervalSince1970.rounded(.down)); lastScanAt = nil; trackCount = 0; self.copyFiles = copyFiles
    }
}
public enum VisualizerStyle: String, Codable, CaseIterable, Sendable {
    case bars, spectrum, waveform, circular, ambient
    public var label: String {
        switch self { case .bars: return "Frequency bars"; case .spectrum: return "Spectrum"; case .waveform: return "Waveform"; case .circular: return "Circular"; case .ambient: return "Ambient" }
    }
}
/// A section's tile on the Library page.
public struct LibraryTile: Codable, Equatable, Sendable {
    public enum Picture: String, Codable, CaseIterable, Sendable {
        /// a drawing made for the section, one cover, a record, many covers, or a planet as on the mixes
        case own, cover, record, wall, planet
        public var label: String {
            switch self {
            case .own: return "Its Own Drawing"; case .cover: return "One Large Cover"; case .record: return "A Record"
            case .wall: return "A Wall of Covers"; case .planet: return "A Planet"
            }
        }
    }
    public var picture: Picture
    /// 0xRRGGBB
    public var color: Int
    public var wide: Bool
    public init(picture: Picture = .own, color: Int, wide: Bool = false) { self.picture = picture; self.color = color; self.wide = wide }
    public static let colors = [0x8A5BD6, 0x1A7F93, 0xD95F1E, 0xD4358A, 0xE0304F, 0x3A6AD0, 0x2F9A63, 0xC9942A, 0x4A4F63]
}

public enum HomeItem: String, Codable, CaseIterable, Sendable {
    case playlists, artists, albums, songs, genres, favorites, savedLoops
    /// The arrangement the user chose on 2026-12-30.
    public static let defaults: [HomeItem] = [.playlists, .albums, .artists, .songs]
    /// The tile before the user changes it.
    public var firstTile: LibraryTile {
        switch self {
        case .playlists: return LibraryTile(color: 0x8A5BD6, wide: true)
        case .albums: return LibraryTile(color: 0x1A7F93)
        case .artists: return LibraryTile(color: 0xD95F1E)
        case .songs: return LibraryTile(color: 0xD4358A, wide: true)
        case .favorites: return LibraryTile(color: 0xE0304F, wide: true)
        case .genres: return LibraryTile(color: 0x4E8A40)
        case .savedLoops: return LibraryTile(color: 0x4A5BB5)
        }
    }
    /// A saved list without what is no longer offered (Listening Recap and Milestones are in the profile only), each once.
    static func known(_ saved: [String]?) -> [HomeItem] {
        guard let saved else { return defaults }
        var out: [HomeItem] = []
        for i in saved.compactMap(HomeItem.init(rawValue:)) where !out.contains(i) { out.append(i) }
        return out
    }
}

extension MixPreferences {
    /// AutoMix is off until the user turns it on (Android default).
    public static var androidDefaults: MixPreferences { var p = MixPreferences(); p.enabled = false; return p }
}

/// Everything Seemless stores, written as one JSON document.
public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public static let currentSchema = 4
    public var schemaVersion = LibrarySnapshot.currentSchema
    public var tracks: [Track] = []
    public var loops: [SavedLoop] = []
    public var analyses: [AnalysisRecord] = []
    public var settings = PlayerSettings()
    // schema 2
    public var playlists: [Playlist] = []
    public var smartPlaylists: [SmartPlaylist] = []
    /// Milestone id → day it was reached (insert-only). Stored as "achievements", its name before 1.3.
    public var milestones: [String: LocalDate] = [:]
    /// The queue and position at the last save, restored (paused) at the next launch.
    public var playback: PlaybackSnapshot?
    // schema 3
    public var folders: [MusicFolder] = []
    // schema 4
    /// Songs recognised with Shazam (history; linked to library songs where the user chose).
    public var recognitions: [RecognitionRecord] = []
    /// Personalised-mix choices: exclusions, custom names, removed and refreshed mixes.
    public var mixPreferences = ForYouPreferences()
    /// Artists the user follows (New ranks them higher). Optional key: older libraries decode unchanged.
    public var followedArtists: [FollowedArtist] = []
    /// Albums made favourites, apart from favourite songs. Optional key.
    public var favoriteAlbums: [FavoriteAlbum] = []
    /// The same for artists. Optional key.
    public var favoriteArtists: [FavoriteArtist] = []
    /// The songs in Rotation and what the user took out of it.
    public var rotation = RotationState()
    /// The other mixes and which of them are on show. Made anew on every iPhone, so it is not synced.
    public var mixShelf = MixShelf()
    /// Finished monthly and yearly Replays, by id ("2026", "2026-03"): kept as they were when the period ended.
    public var replays: [String: Replay] = [:]
    /// When the user last cleared the listening history (ms): older listens do not come back from another iPhone.
    public var historyClearedAt: Int64?
    public init() {}

    enum CodingKeys: String, CodingKey { case schemaVersion, tracks, loops, analyses, settings, playlists, smartPlaylists, playback, folders, recognitions, mixPreferences, followedArtists, favoriteAlbums, favoriteArtists, rotation, replays, historyClearedAt, mixShelf
        case milestones = "achievements"
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        loops = try c.decodeIfPresent([SavedLoop].self, forKey: .loops) ?? []
        analyses = try c.decodeIfPresent([AnalysisRecord].self, forKey: .analyses) ?? []
        settings = try c.decodeIfPresent(PlayerSettings.self, forKey: .settings) ?? PlayerSettings()
        playlists = try c.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
        smartPlaylists = try c.decodeIfPresent([SmartPlaylist].self, forKey: .smartPlaylists) ?? []
        milestones = try c.decodeIfPresent([String: LocalDate].self, forKey: .milestones) ?? [:]
        playback = try? c.decodeIfPresent(PlaybackSnapshot.self, forKey: .playback)
        folders = try c.decodeIfPresent([MusicFolder].self, forKey: .folders) ?? []
        recognitions = (try? c.decodeIfPresent([RecognitionRecord].self, forKey: .recognitions)) ?? []
        mixPreferences = (try? c.decodeIfPresent(ForYouPreferences.self, forKey: .mixPreferences)) ?? ForYouPreferences()
        followedArtists = (try? c.decodeIfPresent([FollowedArtist].self, forKey: .followedArtists)) ?? []
        favoriteAlbums = (try? c.decodeIfPresent([FavoriteAlbum].self, forKey: .favoriteAlbums)) ?? []
        favoriteArtists = (try? c.decodeIfPresent([FavoriteArtist].self, forKey: .favoriteArtists)) ?? []
        rotation = (try? c.decodeIfPresent(RotationState.self, forKey: .rotation)) ?? RotationState()
        mixShelf = (try? c.decodeIfPresent(MixShelf.self, forKey: .mixShelf)) ?? MixShelf()
        replays = (try? c.decodeIfPresent([String: Replay].self, forKey: .replays)) ?? [:]
        historyClearedAt = (try? c.decodeIfPresent(Int64.self, forKey: .historyClearedAt)) ?? nil
    }
}

public struct PlaybackSnapshot: Codable, Equatable, Sendable {
    public var queue: [UUID]
    public var index: Int
    public var positionMs: Int64
    public var unshuffled: [UUID]?
    public init(queue: [UUID], index: Int, positionMs: Int64, unshuffled: [UUID]?) { self.queue = queue; self.index = index; self.positionMs = positionMs; self.unshuffled = unshuffled }
}

/// Upgrades of the stored library. Every version only adds data, so an upgrade never loses anything:
/// - 1 → 2: tracks gain favourite/rating/skips/unloopable, user lyrics, loudness, AutoMix analysis,
///   fingerprint and tag-edit fields; settings gain playback, sound, theme and integration options;
///   playlists, smart playlists and achievements are added. Missing fields take their defaults.
/// Before the first save in a newer schema the old file is copied to `library-v<old>-backup.json`.
public enum LibraryMigration {
    public static func needsBackup(_ s: LibrarySnapshot) -> Bool { s.schemaVersion < LibrarySnapshot.currentSchema }
    /// - 2 → 3: tracks gain composer, favourite date, music-folder location, artwork and library-only
    ///   edit markers; saved loops gain last use and pass count; settings gain sort orders, accent mode and
    ///   music folders. Missing fields take their defaults; nothing is removed.
    /// - 3 → 4 (1.2.2): playlists gain a favourite date; tracks gain the "listed under" primary artist and
    ///   metadata provenance; settings gain the loop-features switch, playlist filter and the 1.2.2
    ///   appearance and discovery settings. All optional or defaulted; nothing is removed.
    public static func migrate(_ s: inout LibrarySnapshot) {
        if s.schemaVersion < LibrarySnapshot.currentSchema { s.schemaVersion = LibrarySnapshot.currentSchema }
    }
}

/// `m:ss` (or `h:mm:ss`) for a duration in milliseconds.
public func formatTime(_ ms: Int64) -> String {
    let total = max(ms, 0) / 1000
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%lld:%02lld:%02lld", h, m, s) : String(format: "%lld:%02lld", m, s)
}
