import Foundation

/// Optional background work (loop detection, loudness, AutoMix analysis), strictly one job at a time.
///
/// Everything that decodes a whole file goes through one queue, so a song change can never start several
/// decoders at once. Work for a song that is no longer playing is cancelled, automatic work waits a
/// moment before it starts (skipping through songs then costs nothing), and the queue can be held back
/// or stopped when the device is hot. Thread-safe.
public final class BackgroundWorkQueue: @unchecked Sendable {
    public enum Priority: Int, Comparable, Sendable {
        /// A library scan.
        case scan
        /// Preparation for the song that follows.
        case next
        /// The song that is playing.
        case current
        /// Something the user asked for explicitly; it runs even when automatic work is held back.
        case requested
        public static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
    }

    /// What automatic work may do.
    public enum Mode: Int, Sendable {
        case normal
        /// Nothing automatic starts; a running job finishes.
        case deferred
        /// Nothing automatic starts, and a running automatic job stops and starts again later.
        case stopped
    }

    /// Does the job. Returns false when it stopped early because `flag` was cancelled.
    public typealias Work = (_ flag: CancellationFlag) -> Bool

    private final class Job {
        let key: String, order: Int, notBefore: Date, work: Work, cancelled: () -> Void
        var priority: Priority
        var flag = CancellationFlag()
        var dropped = false
        init(key: String, order: Int, notBefore: Date, priority: Priority, work: @escaping Work, cancelled: @escaping () -> Void) {
            self.key = key; self.order = order; self.notBefore = notBefore; self.priority = priority; self.work = work; self.cancelled = cancelled
        }
    }

    private let lock = NSLock()
    private let queue: DispatchQueue
    private var waiting: [Job] = []
    private var running: Job?
    private var order = 0
    private var mode = Mode.normal
    private var started = 0
    private var holdsScans = false

    public init(label: String = "Seemless background work", qos: DispatchQoS = .utility) {
        queue = DispatchQueue(label: label, qos: qos)
    }

    /// Jobs started so far (diagnostics and tests).
    public var startedCount: Int { lock.lock(); defer { lock.unlock() }; return started }
    /// Jobs waiting or running.
    public var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return waiting.count + (running == nil ? 0 : 1) }
    public var runningKey: String? { lock.lock(); defer { lock.unlock() }; return running?.key }

    /// Adds a job. Returns false when the same `key` is already waiting or running.
    /// `cancelled` is called (on any thread) when the job is cancelled before it finished.
    @discardableResult
    public func submit(key: String, priority: Priority, delay: TimeInterval = 0, cancelled: @escaping () -> Void = {}, work: @escaping Work) -> Bool {
        lock.lock()
        if waiting.contains(where: { $0.key == key }) || (running?.key == key && running?.dropped == false) { lock.unlock(); return false }
        order += 1
        waiting.append(Job(key: key, order: order, notBefore: Date().addingTimeInterval(delay), priority: priority, work: work, cancelled: cancelled))
        lock.unlock()
        pump()
        return true
    }

    /// Raises the priority of a job (the user asks for something that was queued automatically).
    public func promote(key: String, to p: Priority) {
        lock.lock()
        for j in waiting where j.key == key && j.priority < p { j.priority = p }
        if let r = running, r.key == key, r.priority < p { r.priority = p }
        lock.unlock()
        pump()
    }

    /// Cancels every job the predicate matches, waiting or running.
    public func cancel(where matches: (_ key: String, _ priority: Priority) -> Bool) {
        lock.lock()
        let gone = waiting.filter { matches($0.key, $0.priority) }
        waiting.removeAll { matches($0.key, $0.priority) }
        if let r = running, !r.dropped, matches(r.key, r.priority) { r.dropped = true; r.flag.cancel() }
        lock.unlock()
        for j in gone { j.cancelled() }
    }

    public func setMode(_ m: Mode) {
        lock.lock()
        mode = m
        if m == .stopped, let r = running, r.priority < .requested { r.flag.cancel() }
        lock.unlock()
        pump()
    }

    /// While nobody can see the app, scans wait: only what the playing music needs is analysed.
    public func setHoldsScans(_ on: Bool) {
        lock.lock(); holdsScans = on; lock.unlock()
        pump()
    }

    private func pump() {
        lock.lock()
        guard running == nil else { lock.unlock(); return }
        let now = Date()
        let allowed = waiting.filter { (mode == .normal && !(holdsScans && $0.priority == .scan)) || $0.priority == .requested }
        let ready = allowed.filter { $0.notBefore <= now || $0.priority == .requested }
        guard let job = ready.max(by: { $0.priority != $1.priority ? $0.priority < $1.priority : $0.order > $1.order }) else {
            let wake = allowed.map(\.notBefore).min()
            lock.unlock()
            if let wake { queue.asyncAfter(deadline: .now() + max(0.01, wake.timeIntervalSince(now))) { [weak self] in self?.pump() } }
            return
        }
        waiting.removeAll { $0 === job }
        running = job
        started += 1
        lock.unlock()
        queue.async { [weak self] in self?.run(job) }
    }

    private func run(_ job: Job) {
        let finished = job.work(job.flag)
        lock.lock()
        running = nil
        let dropped = job.dropped
        if !finished && !dropped {
            // stopped to let the device cool down: the job starts again when work is allowed
            job.flag = CancellationFlag()
            waiting.append(job)
        }
        lock.unlock()
        if !finished && dropped { job.cancelled() }
        pump()
    }
}
