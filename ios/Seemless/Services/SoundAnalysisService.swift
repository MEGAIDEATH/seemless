import Foundation
import SeemlessCore

/// Measures loudness (BS.1770) and AutoMix structure for tracks in the background, once per file,
/// and stores the results on the track. Playback only reads them. Measuring decodes the whole file, so
/// it waits until a song has been playing for a moment and stops when the song is skipped.
final class SoundAnalysisService {
    private let library: LibraryModel
    private let work: BackgroundWorkQueue
    static let settleDelay: TimeInterval = 2
    /// Everyone waiting for a result that is being measured, by job key.
    private var waiting: [String: [() -> Void]] = [:]
    /// Files that could not be measured are not decoded again and again.
    private var failed = Set<String>()

    init(library: LibraryModel, work: BackgroundWorkQueue = ResourceGovernor.shared.work) { self.library = library; self.work = work }

    /// Calls `done` on the main thread with the track's loudness, measuring it first if needed. Not
    /// called when the measurement is cancelled.
    func loudness(for t: Track, done: @escaping (LoudnessResult?) -> Void) {
        if let l = t.loudness { done(l); return }
        measure(t, kind: "loudness", priority: .current, done: { [weak self] in done(self?.library.track(t.id)?.loudness) },
                run: { try LoudnessMeter.measure(Decoders.open($0), cancel: $1) }, store: { $0.loudness = $1 })
    }

    /// Calls `done` on the main thread with the track's AutoMix analysis. Not called when cancelled.
    func mixAnalysis(for t: Track, isNext: Bool = false, done: @escaping (MixAnalysis?) -> Void) {
        func current(_ t: Track?) -> MixAnalysis? { t?.mixAnalysis.flatMap { $0.version == mixAnalysisVersion ? $0 : nil } }
        if let m = current(library.track(t.id) ?? t) { done(m); return }
        measure(t, kind: "mix", priority: isNext ? .next : .current, done: { [weak self] in done(current(self?.library.track(t.id))) },
                run: { try MixAnalyzer.analyze(Decoders.factory($0), cancel: $1) }, store: { $0.mixAnalysis = $1 })
    }

    /// The playing song or the one after it changed: work for other songs stops.
    func keepOnly(_ ids: Set<UUID>) {
        var gone: [String] = []
        work.cancel { key, _ in
            guard key.hasPrefix("sound-"), !ids.contains(where: { key.hasSuffix($0.uuidString) }) else { return false }
            gone.append(key)
            return true
        }
        for k in gone { waiting[k] = nil }
    }

    private func measure<R>(_ t: Track, kind: String, priority: BackgroundWorkQueue.Priority, done: @escaping () -> Void,
                            run: @escaping (URL, CancellationFlag) throws -> R, store: @escaping (inout Track, R) -> Void) {
        let id = t.id, url = library.fileURL(t), key = "sound-\(kind)-\(id.uuidString)"
        if failed.contains(key) { done(); return }
        if waiting[key] != nil { waiting[key]?.append(done); work.promote(key: key, to: priority); return }
        waiting[key] = [done]
        work.submit(key: key, priority: priority, delay: Self.settleDelay) { [weak self] flag in
            if flag.isCancelled { return false }
            var result: R?
            do { result = try run(url, flag) } catch is AnalysisCancelledError { return false } catch {
                Diagnostics.shared.log.record(.background, "\(kind) analysis failed", track: id, error: error)
            }
            DispatchQueue.main.async {
                guard let self, let callers = self.waiting.removeValue(forKey: key) else { return }
                if let result { self.library.updateFromPlayback(id) { store(&$0, result) } } else { self.failed.insert(key) }
                for c in callers { c() }
            }
            return true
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
