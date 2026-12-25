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
    public var rating: Int = 0
    public var skipCount: Int = 0
    /// Always play to the end (never loop), like Android's "unloopable".
    public var unloopable: Bool = false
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
        case favorite, disliked, rating, skipCount, unloopable, userLyrics, userLyricsSource, loudness, manualGainDb, mixAnalysis, contentHash
        case originalTags, tagsWrittenToFile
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
        unloopable = try c.decodeIfPresent(Bool.self, forKey: .unloopable) ?? false; userLyrics = try c.decodeIfPresent(String.self, forKey: .userLyrics)
        userLyricsSource = try? c.decodeIfPresent(LyricsSourceType.self, forKey: .userLyricsSource)
        loudness = try? c.decodeIfPresent(LoudnessResult.self, forKey: .loudness); manualGainDb = try c.decodeIfPresent(Double.self, forKey: .manualGainDb) ?? 0
        mixAnalysis = try? c.decodeIfPresent(MixAnalysis.self, forKey: .mixAnalysis); contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        originalTags = try? c.decodeIfPresent(TagSnapshot.self, forKey: .originalTags)
        tagsWrittenToFile = try c.decodeIfPresent(Bool.self, forKey: .tagsWrittenToFile) ?? false
    }

    public var displayArtist: String { artist?.isEmpty == false ? artist! : "Unknown Artist" }

    /// Current tag values.
    public var tagSnapshot: TagSnapshot {
        TagSnapshot(title: title, artist: artist, album: album, albumArtist: albumArtist, genre: genre, year: year, trackNumber: trackNumber, discNumber: discNumber)
    }
    public mutating func apply(_ t: TagSnapshot) {
        title = t.title; artist = t.artist; album = t.album; albumArtist = t.albumArtist; genre = t.genre; year = t.year; trackNumber = t.trackNumber; discNumber = t.discNumber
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
    /// Online lyrics lookups (LRCLIB) need this permission; nothing is sent without it.
    public var onlineLyrics: Bool = false
    /// Missing cover art from MusicBrainz / Cover Art Archive (off until the user allows it).
    public var onlineArtwork: Bool = false
    public var lastFmEnabled: Bool = false
    public var listenBrainzEnabled: Bool = false
    public var achievementNotices: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case loopPlayback, useDetectedLoopByDefault, analyzeOnPlay, playIntroOnce, crossfadeOverrideMs
        case repeatMode, shuffle, shuffleSettings, gapless, normalizationEnabled, normalizationMode, normalizationTargetLufs, eqEnabled, eqProfile
        case eqCustomPresets, autoMix, theme, themeMode, accentColor, accentFromArtwork, customBackground, visualizer, visualizerStyle, historyEnabled
        case homeItems, onlineLyrics, onlineArtwork, lastFmEnabled, listenBrainzEnabled, achievementNotices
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
        homeItems = v(.homeItems, def.homeItems); onlineLyrics = v(.onlineLyrics, def.onlineLyrics); onlineArtwork = v(.onlineArtwork, def.onlineArtwork); lastFmEnabled = v(.lastFmEnabled, def.lastFmEnabled)
        listenBrainzEnabled = v(.listenBrainzEnabled, def.listenBrainzEnabled); achievementNotices = v(.achievementNotices, def.achievementNotices)
    }
}

/// Tag values of a track (editing, undo, writing to files).
public struct TagSnapshot: Codable, Equatable, Sendable {
    public var title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, year: Int?, trackNumber: Int?, discNumber: Int?
    public init(title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, year: Int?, trackNumber: Int?, discNumber: Int?) {
        self.title = title; self.artist = artist; self.album = album; self.albumArtist = albumArtist; self.genre = genre; self.year = year
        self.trackNumber = trackNumber; self.discNumber = discNumber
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
    public init(id: UUID = UUID(), name: String, trackIds: [UUID] = [], createdAt: Date = Date()) {
        // whole seconds: the library is stored with ISO-8601 dates, which keep no fractions
        let whole = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
        self.id = id; self.name = name; self.trackIds = trackIds; self.createdAt = whole; updatedAt = whole
    }
}

public enum AppTheme: String, Codable, CaseIterable, Sendable {
    case classic, oled, midnight, deepViolet, aurora, warmPaper, graphite, ocean, darkEmerald, roseDusk, custom
    public var label: String {
        switch self {
        case .classic: return "Classic"; case .oled: return "OLED Black"; case .midnight: return "Midnight"; case .deepViolet: return "Deep Violet"
        case .aurora: return "Aurora"; case .warmPaper: return "Warm Paper"; case .graphite: return "Graphite"; case .ocean: return "Ocean"
        case .darkEmerald: return "Dark Emerald"; case .roseDusk: return "Rose Dusk"; case .custom: return "Custom"
        }
    }
}
public enum ThemeMode: String, Codable, CaseIterable, Sendable { case system, light, dark }
public enum VisualizerStyle: String, Codable, CaseIterable, Sendable {
    case bars, spectrum, waveform, circular, ambient
    public var label: String {
        switch self { case .bars: return "Frequency bars"; case .spectrum: return "Spectrum"; case .waveform: return "Waveform"; case .circular: return "Circular"; case .ambient: return "Ambient" }
    }
}
public enum HomeItem: String, Codable, CaseIterable, Sendable {
    case playlists, artists, albums, songs, genres, favorites, savedLoops, recap, achievements
    public static let defaults: [HomeItem] = [.playlists, .artists, .albums, .songs]
}

extension MixPreferences {
    /// AutoMix is off until the user turns it on (Android default).
    public static var androidDefaults: MixPreferences { var p = MixPreferences(); p.enabled = false; return p }
}

/// Everything Seemless stores, written as one JSON document.
public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public static let currentSchema = 2
    public var schemaVersion = LibrarySnapshot.currentSchema
    public var tracks: [Track] = []
    public var loops: [SavedLoop] = []
    public var analyses: [AnalysisRecord] = []
    public var settings = PlayerSettings()
    // schema 2
    public var playlists: [Playlist] = []
    public var smartPlaylists: [SmartPlaylist] = []
    /// Achievement id → day it was unlocked (insert-only).
    public var achievements: [String: LocalDate] = [:]
    /// The queue and position at the last save, restored (paused) at the next launch.
    public var playback: PlaybackSnapshot?
    public init() {}

    enum CodingKeys: String, CodingKey { case schemaVersion, tracks, loops, analyses, settings, playlists, smartPlaylists, achievements, playback }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        loops = try c.decodeIfPresent([SavedLoop].self, forKey: .loops) ?? []
        analyses = try c.decodeIfPresent([AnalysisRecord].self, forKey: .analyses) ?? []
        settings = try c.decodeIfPresent(PlayerSettings.self, forKey: .settings) ?? PlayerSettings()
        playlists = try c.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
        smartPlaylists = try c.decodeIfPresent([SmartPlaylist].self, forKey: .smartPlaylists) ?? []
        achievements = try c.decodeIfPresent([String: LocalDate].self, forKey: .achievements) ?? [:]
        playback = try? c.decodeIfPresent(PlaybackSnapshot.self, forKey: .playback)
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
    public static func migrate(_ s: inout LibrarySnapshot) {
        if s.schemaVersion < 2 { s.schemaVersion = 2 }
    }
}

/// `m:ss` (or `h:mm:ss`) for a duration in milliseconds.
public func formatTime(_ ms: Int64) -> String {
    let total = max(ms, 0) / 1000
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%lld:%02lld:%02lld", h, m, s) : String(format: "%lld:%02lld", m, s)
}
