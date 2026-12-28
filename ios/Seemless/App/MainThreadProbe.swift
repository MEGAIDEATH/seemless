import Foundation

// TEMPORARY: finds out what the app does while a menu hangs the test iPhone. To be removed again.
#if targetEnvironment(simulator)
private var probeFile: Int32 = -1
private var probeMain: pthread_t?
private let probeFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 90)

enum MainThreadProbe {
    private static var counts: [String: Int] = [:]
    private static let lock = NSLock()

    static func count(_ name: String) { lock.lock(); counts[name, default: 0] += 1; lock.unlock() }

    static func start() {
        probeFile = open("/tmp/probe.log", O_WRONLY | O_CREAT | O_APPEND, 0o666)
        probeMain = pthread_self()
        probeFrames.initialize(repeating: nil, count: 90)
        signal(SIGUSR2) { _ in
            backtrace_symbols_fd(probeFrames, backtrace(probeFrames, 90), probeFile)
        }
        let t = Thread {
            var answered = Date(), asked = Date(), waiting = false, lastLine = Date.distantPast, lastDump = Date.distantPast
            while true {
                usleep(500_000)
                lock.lock(); let isWaiting = waiting; lock.unlock()
                let now = Date()
                if !isWaiting {
                    lock.lock(); waiting = true; asked = now; lock.unlock()
                    DispatchQueue.main.async { lock.lock(); waiting = false; answered = Date(); lock.unlock() }
                }
                lock.lock(); let stall = waiting ? now.timeIntervalSince(asked) : answered.timeIntervalSince(asked); lock.unlock()
                if now.timeIntervalSince(lastLine) > 5 {
                    lastLine = now
                    lock.lock(); let c = counts; counts = [:]; lock.unlock()
                    var u = rusage(); getrusage(RUSAGE_SELF, &u)
                    let line = "\(ISO8601DateFormatter().string(from: now)) cpu \(u.ru_utime.tv_sec + u.ru_stime.tv_sec) s, main answers in \(String(format: "%.1f", stall)) s, \(c.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))\n"
                    line.withCString { _ = write(probeFile, $0, strlen($0)) }
                }
                if stall > 3, now.timeIntervalSince(lastDump) > 4, let main = probeMain {
                    lastDump = now
                    let head = "STALL \(String(format: "%.1f", stall)) s\n"
                    head.withCString { _ = write(probeFile, $0, strlen($0)) }
                    pthread_kill(main, SIGUSR2)
                }
            }
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
}
#else
enum MainThreadProbe { static func count(_ name: String) {}; static func start() {} }
#endif
