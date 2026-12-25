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

    public var displayArtist: String { artist?.isEmpty == false ? artist! : "Unknown Artist" }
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
    public init() {}
}

/// Everything Seemless stores, written as one JSON document.
public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var tracks: [Track] = []
    public var loops: [SavedLoop] = []
    public var analyses: [AnalysisRecord] = []
    public var settings = PlayerSettings()
    public init() {}
}

/// `m:ss` (or `h:mm:ss`) for a duration in milliseconds.
public func formatTime(_ ms: Int64) -> String {
    let total = max(ms, 0) / 1000
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%lld:%02lld:%02lld", h, m, s) : String(format: "%lld:%02lld", m, s)
}
