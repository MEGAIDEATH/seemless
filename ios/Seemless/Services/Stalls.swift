import Foundation
import SeemlessCore

/// Notices when the main thread was busy for so long that the app did not answer taps, and writes it into the event log
/// of the report. Costs two clock readings per turn of the run loop.
final class Stalls: ObservableObject {
    static let shared = Stalls()
    /// For the UI test with a large library: every long turn since the last look, in milliseconds.
    @Published private(set) var seen: [Int] = []
    private var began: CFAbsoluteTime = 0, observer: CFRunLoopObserver?, noted = 0
    let counts = ProcessInfo.processInfo.arguments.contains { ["-uiTestMany", "-uiTestStalls"].contains($0) }

    func start() {
        guard observer == nil else { return }
        let all = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let o = CFRunLoopObserverCreateWithHandler(nil, all, true, 0) { [weak self] _, what in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if what == .afterWaiting { self.began = now; return }
            let ms = Int((now - self.began) * 1000)
            // asleep in the background is not busy
            guard self.began > 0, ms >= 250, ms < 30_000, !ResourceGovernor.shared.inBackground else { return }
            if self.counts { self.began = now; DispatchQueue.main.async { self.seen.append(ms) } }
            if self.noted < 60 { self.noted += 1; Diagnostics.shared.log.record(.system, "app did not answer", detail: "\(ms) ms") }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
    }
    func forget() { seen = [] }
}
