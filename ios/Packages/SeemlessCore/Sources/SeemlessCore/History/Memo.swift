import Foundation

/// Remembers answers that depend on nothing but the question: the same artist, album and genre names are looked at for
/// every song, again after each change. Starts over when it is full. Thread-safe.
final class Memo<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [Key: Value] = [:]
    private let limit: Int
    init(limit: Int = 20_000) { self.limit = limit }

    func value(_ k: Key, _ make: () -> Value) -> Value {
        lock.lock()
        if let v = known[k] { lock.unlock(); return v }
        lock.unlock()
        // outside the lock: making one answer may need another one
        let v = make()
        lock.lock()
        if known.count >= limit { known.removeAll(keepingCapacity: true) }
        known[k] = v
        lock.unlock()
        return v
    }
}
