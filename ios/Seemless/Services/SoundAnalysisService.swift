import Foundation
import SeemlessCore

/// Measures loudness (BS.1770) and AutoMix structure for tracks in the background, once per file,
/// and stores the results on the track. Playback only reads them.
final class SoundAnalysisService {
    private let library: LibraryModel
    private let queue = DispatchQueue(label: "Seemless sound analysis", qos: .utility)
    private var inFlight = Set<String>()

    init(library: LibraryModel) { self.library = library }

    /// Calls `done` on the main thread with the track's loudness (measuring it first if needed).
    func loudness(for t: Track, done: @escaping (LoudnessResult?) -> Void) {
        if let l = t.loudness { done(l); return }
        let key = "L\(t.id)"
        guard inFlight.insert(key).inserted else { return }
        let url = library.fileURL(t), id = t.id
        queue.async { [weak self] in
            let r = try? LoudnessMeter.measure(Decoders.factory(url)())
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight.remove(key)
                if let r { self.library.update(id) { $0.loudness = r } }
                done(r)
            }
        }
    }

    /// Calls `done` on the main thread with the track's AutoMix analysis.
    func mixAnalysis(for t: Track, done: @escaping (MixAnalysis?) -> Void) {
        if let m = t.mixAnalysis, m.version == mixAnalysisVersion { done(m); return }
        let key = "M\(t.id)"
        guard inFlight.insert(key).inserted else { return }
        let url = library.fileURL(t), id = t.id
        queue.async { [weak self] in
            let m = try? MixAnalyzer.analyze(Decoders.factory(url))
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight.remove(key)
                if let m { self.library.update(id) { $0.mixAnalysis = m } }
                done(m)
            }
        }
    }

    /// The linear playback gain for a track under the current settings (album gain uses the album's tracks).
    func gain(for t: Track) -> Float {
        let s = library.settings
        guard s.normalizationEnabled else { return LoudnessNormalization.linear(t.manualGainDb) }
        var measurement = t.loudness
        if s.normalizationMode == .album, let album = t.album, !album.isEmpty {
            let mates = library.tracks.filter { $0.album == album && ($0.albumArtist ?? $0.artist) == (t.albumArtist ?? t.artist) }
            measurement = LoudnessNormalization.album(mates.compactMap { m in m.loudness.map { ($0, Double(m.durationMs) / 1000) } }) ?? measurement
        }
        return LoudnessNormalization.linear(LoudnessNormalization.decide(measurement, targetLufs: s.normalizationTargetLufs, manualDb: t.manualGainDb).appliedDb)
    }
}
