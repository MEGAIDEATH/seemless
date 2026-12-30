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

    /// The transition rendered last, so a song on repeat, a seek or a changed setting does not render it again.
    private var rendered: (key: String, mix: RenderedMix)?

    /// Renders the AutoMix transition between two analysed songs. `done` gets nil when they are better left unmixed.
    /// Not called when cancelled.
    func liveMix(from a: Track, _ ma: MixAnalysis, to b: Track, _ mb: MixAnalysis, sameAlbumInOrder: Bool, done: @escaping (RenderedMix?) -> Void) {
        let key = "sound-live-\(a.id.uuidString)-\(b.id.uuidString)"
        if let r = rendered, r.key == key { done(r.mix); return }
        if failed.contains(key) { done(nil); return }
        let openA = Decoders.factory(library.fileURL(a)), openB = Decoders.factory(library.fileURL(b))
        let context = LiveMixPlanner.Context(sameAlbumInOrder: sameAlbumInOrder, genreA: a.genre, genreB: b.genre, repeating: a.id == b.id)
        waiting[key] = [{ [weak self] in done(self?.rendered.flatMap { $0.key == key ? $0.mix : nil }) }]
        // a job for the same pair that is still running answers the newest caller
        work.submit(key: key, priority: .next) { [weak self] flag in
            var mix: RenderedMix?
            do {
                let ea = try LiveMix.analyse(openA, ending: true, known: ma, cancel: flag)
                let sb = try LiveMix.analyse(openB, ending: false, known: mb, cancel: flag)
                let plan = LiveMixPlanner.plan(ea, sb, context)
                if plan.kind != .gapless { mix = try LiveMix.render(plan, a: openA, b: openB, cancel: flag) }
            } catch is AnalysisCancelledError { return false } catch {
                Diagnostics.shared.log.record(.background, "transition could not be rendered", track: b.id, error: error)
            }
            if flag.isCancelled { return false }
            DispatchQueue.main.async {
                guard let self, let callers = self.waiting.removeValue(forKey: key) else { return }
                if let mix { self.rendered = (key, mix) } else { self.failed.insert(key) }
                for c in callers { c() }
            }
            return true
        }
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
