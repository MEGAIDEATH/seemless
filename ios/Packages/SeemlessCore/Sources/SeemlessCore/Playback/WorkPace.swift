import Foundation

/// How often work that follows every change may really be done: never twice at once, never more often than `interval`,
/// and not at all while it may not (nobody can see the app, or the iPhone is hot). Requests that come meanwhile are one
/// request. This only decides; the caller does the work and the waiting.
public struct WorkPace: Sendable {
    public enum Step: Equatable, Sendable { case run, wait(TimeInterval), nothing }
    public private(set) var wanted = false
    public private(set) var running = false
    private var last: Date?
    public init() {}

    public mutating func ask() { wanted = true }
    /// Work done for another reason counts as well.
    public mutating func noteDone(at now: Date) { last = now; if !running { wanted = false } }
    public mutating func next(now: Date, interval: TimeInterval, allowed: Bool) -> Step {
        guard wanted, !running, allowed else { return .nothing }
        if let last {
            // a clock that was set back must not hold it for ever
            let since = now.timeIntervalSince(last)
            if since >= 0, since < interval { return .wait(interval - since) }
        }
        wanted = false; running = true; last = now
        return .run
    }
    public mutating func finished() { running = false }
}
