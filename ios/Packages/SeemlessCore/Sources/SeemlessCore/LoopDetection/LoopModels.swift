import Foundation

/// Version of the detection algorithm, stored with every analysis so stale results are redone.
/// 4 = the Seemless 1.0 section-loop detector, as used by Android/desktop 1.2.1.
public let loopAlgorithmVersion = 4

/// Shortest loop Smart Loop offers, in seconds.
public let minLoopSeconds = 8.0

/// Per-component scores, each 0...1.
public struct ScoreBreakdown: Codable, Equatable, Sendable {
    /// Spectral-envelope (timbre) similarity of the regions around A and B.
    public var timbre: Double
    /// Pitch-class (harmonic) similarity.
    public var harmony: Double
    /// Loudness match across the seam.
    public var energy: Double
    /// Sample-level waveform continuity at the seam after alignment.
    public var seam: Double
    /// Beat/bar alignment of the loop (0.5 = neutral without a tempo).
    public var beat: Double
    /// Preference for loops long enough to keep the music developing.
    public var length: Double
    /// Multiplicative penalty for silence, fade-outs or sudden level changes (1 = none).
    public var penalty: Double
}

public struct LoopCandidate: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(startFrame)-\(endFrame)" }
    public var startFrame: Int64
    public var endFrame: Int64
    public var sampleRate: Int
    /// Overall compatibility 0...1.
    public var score: Double
    public var breakdown: ScoreBreakdown
    /// Normalised waveform correlation at the seam (-1...1); drives the crossfade curve.
    public var seamCorrelation: Double
    /// Recommended crossfade length in milliseconds.
    public var crossfadeMs: Int
    /// Musical length in beats when a reliable tempo exists.
    public var beats: Int?
    public var explanation: String
    /// Share of the song the loop repeats (shown to the user; not a requirement).
    public var coverage: Double

    public var startMs: Int64 { startFrame * 1000 / Int64(sampleRate) }
    public var endMs: Int64 { endFrame * 1000 / Int64(sampleRate) }
    public var durationMs: Int64 { endMs - startMs }
}

public enum LoopAnalysisOutcome: String, Codable, Sendable { case found, noSuitableLoop }

public struct LoopAnalysisResult: Codable, Sendable {
    public var outcome: LoopAnalysisOutcome
    public var candidates: [LoopCandidate]
    public var sampleRate: Int
    public var channels: Int
    public var totalFrames: Int64
    public var tempoBpm: Double?
    public var tempoConfidence: Double
    /// Peak envelope for the waveform: one byte (0...255, sqrt-scaled) per `waveformHopSeconds`.
    public var waveform: [UInt8]
    public var waveformHopSeconds: Double
    public var analysisMillis: Int64
    public var algorithmVersion: Int = loopAlgorithmVersion
    /// Human-readable reason when no loop was found.
    public var message: String?
    /// True when only the first part of a very long file was analysed.
    public var truncated: Bool = false
    /// True when the thorough search (finer grid) was used.
    public var exhaustive: Bool = false
}

/// A loop region ready for playback.
public struct LoopRegion: Equatable, Sendable {
    public var startFrame: Int64
    public var endFrame: Int64
    public var crossfadeFrames: Int
    /// Seam correlation for the adaptive crossfade curve (clamped to 0...1 when used).
    public var correlation: Double

    public init(startFrame: Int64, endFrame: Int64, crossfadeFrames: Int, correlation: Double) {
        precondition(endFrame > startFrame, "Loop end must be after loop start")
        self.startFrame = startFrame; self.endFrame = endFrame
        self.crossfadeFrames = crossfadeFrames; self.correlation = correlation
    }

    public var lengthFrames: Int64 { endFrame - startFrame }
}
