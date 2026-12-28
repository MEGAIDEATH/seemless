import Foundation
import Combine
import SeemlessCore

/// Runs Smart Loop analysis in the background, one song at a time, and stores the results.
///
/// Automatic analysis belongs to the song that is playing: it waits a moment before it starts, is
/// cancelled when another song starts, and never runs while loop features are off.
final class AnalysisService: ObservableObject {
    enum Status: Equatable { case queued, running(Float), failed(String) }

    @Published private(set) var status: [UUID: Status] = [:]
    private let library: LibraryModel
    private let work: BackgroundWorkQueue
    /// Identifies the latest request for a song, so that a cancelled one cannot change its status later.
    private var requests: [UUID: Int] = [:]
    private var lastRequest = 0
    private var bag: Set<AnyCancellable> = []
    /// How long a song has to stay before automatic analysis starts.
    static let settleDelay: TimeInterval = 2
    /// Called on the main thread when a track's analysis finishes.
    var onFinished: ((UUID) -> Void)?

    init(library: LibraryModel, work: BackgroundWorkQueue = ResourceGovernor.shared.work) {
        self.library = library; self.work = work
        library.$settings.map(\.loopFeaturesEnabled).removeDuplicates().sink { [weak self] on in
            if !on { self?.cancelAutomatic() }
        }.store(in: &bag)
        library.loopExclusionChanged.sink { [weak self] id in
            guard let self, self.library.track(id)?.unloopable == true else { return }
            self.cancelAutomatic { $0 == id }
        }.store(in: &bag)
    }

    func isBusy(_ id: UUID) -> Bool { status[id] != nil && !isFailed(id) }
    func isFailed(_ id: UUID) -> Bool { if case .failed = status[id] { return true }; return false }

    /// Analyses `track` for the user unless a current result exists (or `force`).
    func analyze(_ track: Track, thorough: Bool = false, force: Bool = false) {
        start(track, priority: .requested, thorough: thorough, force: force)
    }

    /// A song without a loop started playing. Not repeated for a file that already failed this session.
    func analyzeAutomatically(_ track: Track, delay: TimeInterval = AnalysisService.settleDelay) {
        guard !isFailed(track.id), UserDefaults.standard.string(forKey: "probe") != "noanalysis" else { return }
        start(track, priority: .current, delay: delay)
    }

    /// Library scan: queues every song without a current result (one at a time, in the background).
    func analyzeAll(_ tracks: [Track]) {
        for t in tracks where library.isAvailable(t) { start(t, priority: .scan) }
    }

    private func start(_ track: Track, priority: BackgroundWorkQueue.Priority, thorough: Bool = false, force: Bool = false, delay: TimeInterval = 0) {
        let id = track.id, size = track.fileSize
        if isBusy(id) { if priority == .requested { work.promote(key: Self.key(id), to: .requested) }; return }
        // with loop features off (or the song excluded) nothing is analysed unless the user asks explicitly
        if !force && (!library.settings.loopFeaturesEnabled || track.unloopable) { return }
        if !force, let a = library.analysis(for: id), a.isCurrent, a.fileSize == size { return }
        let url = library.fileURL(track)
        lastRequest += 1
        let request = lastRequest
        requests[id] = request
        status[id] = .queued
        work.submit(key: Self.key(id), priority: priority, delay: delay, cancelled: { [weak self] in
            DispatchQueue.main.async { self?.finish(id, request, nil) }
        }) { [weak self] flag in
            var lastReport = Date.distantPast
            do {
                if flag.isCancelled { return false }
                let result = try LoopAnalyzer(config: LoopAnalysisConfig(exhaustive: thorough)).analyze(Decoders.factory(url), cancel: flag) { p in
                    let now = Date()
                    guard now.timeIntervalSince(lastReport) > 0.25 else { return }
                    lastReport = now
                    MainThreadProbe.count("analysis \(Int(p * 10))")
                    DispatchQueue.main.async { if let self, self.requests[id] == request { self.status[id] = .running(p) } }
                }
                DispatchQueue.main.async {
                    guard let self, self.finish(id, request, nil) else { return }
                    self.library.setAnalysis(AnalysisRecord(trackId: id, fileSize: size, result: result))
                    self.onFinished?(id)
                }
            } catch is AnalysisCancelledError {
                return false
            } catch {
                Diagnostics.shared.log.record(.background, "loop detection failed", track: id, error: error)
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                DispatchQueue.main.async { self?.finish(id, request, .failed(msg)) }
            }
            return true
        }
    }

    private static func key(_ id: UUID) -> String { "loop-\(id.uuidString)" }

    /// Ends a request; false when a newer request (or a cancellation) has replaced it.
    @discardableResult
    private func finish(_ id: UUID, _ request: Int, _ s: Status?) -> Bool {
        guard requests[id] == request else { return false }
        requests[id] = nil
        status[id] = s
        return true
    }

    // MARK: cancelling

    func cancel(_ id: UUID) { cancelJobs { k, _ in k == id } }

    /// Another song is playing: the analysis started for an earlier one is no longer needed.
    func songChanged(to id: UUID) { cancelJobs { k, p in p == .current && k != id } }

    /// Everything the user did not ask for explicitly (scans included).
    func cancelAutomatic(_ matches: (UUID) -> Bool = { _ in true }) { cancelJobs { k, p in p < .requested && matches(k) } }

    func cancelAll() { cancelJobs { _, _ in true } }

    private func cancelJobs(_ matches: (UUID, BackgroundWorkQueue.Priority) -> Bool) {
        var gone: [UUID] = []
        work.cancel { key, p in
            guard key.hasPrefix("loop-"), let id = UUID(uuidString: String(key.dropFirst(5))), matches(id, p) else { return false }
            gone.append(id)
            return true
        }
        for id in gone where requests[id] != nil { requests[id] = nil; status[id] = nil }
    }

    /// Songs still waiting or being analysed.
    var pendingCount: Int { status.values.filter { if case .failed = $0 { return false }; return true }.count }
}
