import Foundation
import Combine

/// Progress and speed of the running transfers. Apart from the queue, so that only the rows that show a
/// percentage are redrawn while songs arrive (twice a second at most, and only while something runs).
final class DownloadMeter: ObservableObject {
    struct Reading: Equatable {
        var received: Int64 = 0
        var total: Int64?
        /// Bytes per second, 0 while nothing arrives.
        var speed: Double = 0
        var waitingForConnection = false
        var resumable: Bool?
        var fraction: Double? { total.flatMap { $0 > 0 ? min(1, Double(received) / Double($0)) : nil } }
    }
    @Published private(set) var readings: [UUID: Reading] = [:]

    private let lock = NSLock()
    private var raw: [UUID: Reading] = [:]
    private var last: [UUID: (at: Date, bytes: Int64)] = [:]
    private var timer: Timer?

    var totalSpeed: Double { readings.values.reduce(0) { $0 + $1.speed } }

    /// From the transfer's own thread.
    func received(_ id: UUID, _ bytes: Int64, total: Int64?, resumable: Bool?) {
        lock.lock(); defer { lock.unlock() }
        guard var r = raw[id] else { return }
        r.received = bytes; r.waitingForConnection = false
        if let total, total > 0 { r.total = total }
        if let resumable { r.resumable = resumable }
        raw[id] = r
    }
    func waiting(_ id: UUID) { lock.lock(); raw[id]?.waitingForConnection = true; lock.unlock() }

    // MARK: main thread
    func begin(_ id: UUID, received: Int64, total: Int64?) {
        lock.lock(); raw[id] = Reading(received: received, total: total); lock.unlock()
        last[id] = (Date(), received)
        tick()
        if timer == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }
    /// The newest numbers of a transfer.
    func current(_ id: UUID) -> Reading? { lock.lock(); defer { lock.unlock() }; return raw[id] }
    func end(_ id: UUID) {
        lock.lock(); raw[id] = nil; let empty = raw.isEmpty; lock.unlock()
        last[id] = nil
        readings[id] = nil
        if empty { timer?.invalidate(); timer = nil }
    }

    private func tick() {
        lock.lock(); var now = raw; lock.unlock()
        let date = Date()
        for id in now.keys {
            guard var r = now[id] else { continue }
            let old = readings[id]?.speed ?? 0
            if let l = last[id] {
                let dt = date.timeIntervalSince(l.at)
                if dt >= 0.4 {
                    let v = Double(max(0, r.received - l.bytes)) / dt
                    // smoothed: the numbers should be readable
                    r.speed = old == 0 ? v : old * 0.6 + v * 0.4
                    if r.speed < 1 { r.speed = 0 }
                    last[id] = (date, r.received)
                } else { r.speed = old }
            }
            now[id] = r
        }
        if now != readings { readings = now }
    }
}
