import Foundation
import SeemlessCore

/// Runs Smart Loop analysis in the background, one song at a time, and stores the results.
final class AnalysisService: ObservableObject {
    enum Status: Equatable { case queued, running(Float), failed(String) }

    @Published private(set) var status: [UUID: Status] = [:]
    private let library: LibraryModel
    private let queue = DispatchQueue(label: "Seemless analysis", qos: .utility)
    private var cancels: [UUID: CancellationFlag] = [:]
    /// Called on the main thread when a track's analysis finishes.
    var onFinished: ((UUID) -> Void)?

    init(library: LibraryModel) { self.library = library }

    func isBusy(_ id: UUID) -> Bool { status[id] != nil && !isFailed(id) }
    func isFailed(_ id: UUID) -> Bool { if case .failed = status[id] { return true }; return false }

    /// Analyses `track` unless a current result exists (or `force`).
    func analyze(_ track: Track, thorough: Bool = false, force: Bool = false) {
        if isBusy(track.id) { return }
        // with loop features off (or the song excluded) nothing is analysed unless the user asks explicitly
        if !force && (!library.settings.loopFeaturesEnabled || track.unloopable) { return }
        if !force, let a = library.analysis(for: track.id), a.isCurrent, a.fileSize == track.fileSize { return }
        let url = library.fileURL(track)
        let flag = CancellationFlag()
        cancels[track.id] = flag
        status[track.id] = .queued
        let id = track.id, size = track.fileSize
        queue.async { [weak self] in
            var lastReport = Date.distantPast
            do {
                let result = try LoopAnalyzer(config: LoopAnalysisConfig(exhaustive: thorough)).analyze(Decoders.factory(url), cancel: flag) { p in
                    let now = Date()
                    guard now.timeIntervalSince(lastReport) > 0.15 else { return }
                    lastReport = now
                    DispatchQueue.main.async { if self?.status[id] != nil { self?.status[id] = .running(p) } }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.library.setAnalysis(AnalysisRecord(trackId: id, fileSize: size, result: result))
                    self.status[id] = nil
                    self.cancels[id] = nil
                    self.onFinished?(id)
                }
            } catch is AnalysisCancelledError {
                DispatchQueue.main.async { self?.status[id] = nil; self?.cancels[id] = nil }
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                DispatchQueue.main.async { self?.status[id] = .failed(msg); self?.cancels[id] = nil }
            }
        }
    }

    func cancel(_ id: UUID) { cancels[id]?.cancel() }

    /// Library scan: queues every song without a current result (one at a time, in the background).
    func analyzeAll(_ tracks: [Track]) {
        for t in tracks where library.isAvailable(t) { analyze(t) }
    }

    /// Songs still waiting or being analysed.
    var pendingCount: Int { status.values.filter { if case .failed = $0 { return false }; return true }.count }

    func cancelAll() { for (_, c) in cancels { c.cancel() } }
}
