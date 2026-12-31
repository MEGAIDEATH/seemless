import Foundation
import Combine
import SeemlessCore

/// Work that follows every change of the library or the history, done once for many changes (see `WorkPace`). While the
/// app is in the background or the iPhone is hot it waits, and is done when the app is open again: iOS ends an app
/// that keeps computing behind the music. Main thread only.
final class PacedWork {
    private var pace = WorkPace()
    private let interval: () -> TimeInterval
    /// Does the work and calls the closure on the main thread when it is done.
    private let work: (@escaping () -> Void) -> Void
    private var timer: DispatchWorkItem?
    private var sink: AnyCancellable?

    init(interval: @escaping () -> TimeInterval, work: @escaping (@escaping () -> Void) -> Void) {
        self.interval = interval; self.work = work
        let g = ResourceGovernor.shared
        // published values arrive before they are set, so they are looked at a moment later
        sink = g.$thermal.map { _ in () }.merge(with: g.$batterySaver.map { _ in () }, g.$inBackground.map { _ in () })
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.go() }
    }

    func ask() { pace.ask(); go() }
    /// The same was just done because the user asked for it.
    func noteDone() { pace.noteDone(at: Date()) }

    private func go() {
        timer?.cancel(); timer = nil
        switch pace.next(now: Date(), interval: interval(), allowed: ResourceGovernor.shared.allowsUnseenWork) {
        case .nothing: break
        case .wait(let s):
            let w = DispatchWorkItem { [weak self] in self?.go() }
            timer = w
            DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
        case .run:
            work { [weak self] in self?.pace.finished(); self?.go() }
        }
    }
}
