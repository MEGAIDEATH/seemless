import Foundation

// Port of core/shuffle/ShuffleEngine.kt and core/playback/RepeatPolicy.kt.

public struct ShuffleItem: Equatable, Sendable {
    public let id: UUID
    public let artist: String?
    public let album: String?
    public let skipCount: Int
    public let playCount: Int
    /// Epoch ms of the last meaningful play.
    public let lastPlayedAt: Int64?
    public init(id: UUID, artist: String?, album: String?, skipCount: Int = 0, playCount: Int = 0, lastPlayedAt: Int64? = nil) {
        self.id = id; self.artist = artist; self.album = album; self.skipCount = skipCount; self.playCount = playCount; self.lastPlayedAt = lastPlayedAt
    }
}

public enum ShuffleMode: String, Codable, CaseIterable, Sendable { case standard, smart }

public struct ShuffleSettings: Codable, Equatable, Sendable {
    public var mode: ShuffleMode = .smart
    /// Move most skipped tracks toward the end.
    public var skipAware = true
    public var skipBiasStrength: Float = 0.5
    public var diversityStrength: Float = 0.5
    public var deprioritizeRecent = true
    public var recentWindowHours = 24
    public init() {}
}

/// A random source that tests can seed.
public protocol ShuffleRandom { mutating func nextDouble() -> Double; mutating func nextInt(_ bound: Int) -> Int }
public struct SystemShuffleRandom: ShuffleRandom {
    public init() {}
    public mutating func nextDouble() -> Double { Double.random(in: 0..<1) }
    public mutating func nextInt(_ bound: Int) -> Int { Int.random(in: 0..<bound) }
}
public struct SeededShuffleRandom: ShuffleRandom {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    private mutating func next() -> UInt64 { // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func nextDouble() -> Double { Double(next() >> 11) / Double(1 << 53) }
    public mutating func nextInt(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

/// SMART mode draws a weighted random permutation (Efraimidis–Spirakis), then reorders locally to
/// avoid the same artist or album back to back. No track is ever excluded (weight ≥ 0.02).
public struct ShuffleEngine<R: ShuffleRandom> {
    public static var minWeight: Double { 0.02 }
    private var random: R
    public init(random: R) { self.random = random }

    public func weightOf(_ item: ShuffleItem, _ s: ShuffleSettings, now: Int64) -> Double {
        if s.mode == .standard { return 1 }
        var w = 1.0
        if s.skipAware && item.skipCount > 0 { w *= exp(-4.0 * Double(s.skipBiasStrength) * skipScore(item)) }
        if s.deprioritizeRecent, let last = item.lastPlayedAt {
            let window = Double(s.recentWindowHours) * 3_600_000
            let age = Double(now - last)
            if age >= 0 && age <= window { w *= 0.35 + 0.65 * (age / window) }
        }
        return max(Self.minWeight, w)
    }

    public func skipScore(_ item: ShuffleItem) -> Double {
        if item.skipCount <= 0 { return 0 }
        let ratio = Double(item.skipCount) / Double(item.skipCount + item.playCount + 3)
        let confidence = min(1.0, log(1.0 + Double(item.skipCount)) / log(6.0))
        return min(max(ratio * confidence * 1.6, 0), 1)
    }

    /// A shuffled queue without duplicate ids; `first`, when present, stays first.
    public mutating func shuffle(_ items: [ShuffleItem], _ s: ShuffleSettings, first: UUID? = nil, now: Int64) -> [ShuffleItem] {
        var seen = Set<UUID>()
        var unique = items.filter { seen.insert($0.id).inserted }
        var head: ShuffleItem?
        if let f = first, let i = unique.firstIndex(where: { $0.id == f }) { head = unique.remove(at: i) }
        var ordered: [ShuffleItem]
        switch s.mode {
        case .standard:
            ordered = unique
            var i = ordered.count - 1
            while i >= 1 { let j = random.nextInt(i + 1); ordered.swapAt(i, j); i -= 1 }
        case .smart:
            var keyed: [(ShuffleItem, Double)] = []
            for item in unique {
                let w = weightOf(item, s, now: now)
                let u = min(max(random.nextDouble(), 1e-12), 1)
                keyed.append((item, pow(u, 1 / w)))
            }
            ordered = keyed.stableSorted { $0.1 > $1.1 }.map(\.0)
        }
        let diversified = s.diversityStrength > 0 ? Self.diversify(ordered, s.diversityStrength, head) : ordered
        return head.map { [$0] + diversified } ?? diversified
    }

    /// Reshuffles only what comes after `current`.
    public mutating func reshuffleUpcoming(current: ShuffleItem?, upcoming: [ShuffleItem], _ s: ShuffleSettings, now: Int64) -> [ShuffleItem] {
        let rest = shuffle(upcoming.filter { $0.id != current?.id }, s, now: now)
        return current.map { [$0] + rest } ?? rest
    }

    static func diversify(_ input: [ShuffleItem], _ strength: Float, _ head: ShuffleItem?) -> [ShuffleItem] {
        // what is left begins at `start`: taking an item moves only the few before it, not the whole rest
        var pool = input, out: [ShuffleItem] = [], start = 0
        out.reserveCapacity(input.count)
        let window = 1 + Int(strength * 8)
        var prev = head
        while start < pool.count {
            var pick = 0
            if let p = prev {
                let limit = min(window, pool.count - start)
                pick = (0..<limit).first { !sameArtist(pool[start + $0], p) && !sameAlbum(pool[start + $0], p) }
                    ?? (0..<limit).first { !sameArtist(pool[start + $0], p) } ?? 0
            }
            let item = pool[start + pick]
            var i = start + pick
            while i > start { pool[i] = pool[i - 1]; i -= 1 }
            start += 1
            out.append(item); prev = item
        }
        return out
    }

    private static func sameArtist(_ a: ShuffleItem, _ b: ShuffleItem) -> Bool {
        guard let x = a.artist, !x.trimmingCharacters(in: .whitespaces).isEmpty, let y = b.artist else { return false }
        return x.caseInsensitiveCompare(y) == .orderedSame
    }
    private static func sameAlbum(_ a: ShuffleItem, _ b: ShuffleItem) -> Bool {
        guard let x = a.album, !x.trimmingCharacters(in: .whitespaces).isEmpty, let y = b.album else { return false }
        return x.caseInsensitiveCompare(y) == .orderedSame
    }
}

public enum RepeatMode: String, Codable, CaseIterable, Sendable { case off, all, one }

public enum EndBehavior: Sendable { case seamlessLoop, playThrough }

public struct LoopStatus: Sendable {
    public let unloopable: Bool
    public let loopApplied: Bool
    public init(unloopable: Bool, loopApplied: Bool) { self.unloopable = unloopable; self.loopApplied = loopApplied }
}

public enum RepeatPolicy {
    /// Unloopable songs always play through (even over repeat-one); songs with a loop repeat it when seamless repeat is on.
    public static func behavior(seamlessEnabled: Bool, _ s: LoopStatus) -> EndBehavior {
        if s.unloopable || !seamlessEnabled { return .playThrough }
        return s.loopApplied ? .seamlessLoop : .playThrough
    }
    public static func repeatOneAllowed(_ s: LoopStatus) -> Bool { !s.unloopable }

    /// Where the queue goes when a track ends on its own (nil = stop).
    public static func nextIndex(after index: Int, count: Int, repeat mode: RepeatMode, status: LoopStatus) -> Int? {
        guard count > 0 else { return nil }
        if mode == .one && repeatOneAllowed(status) { return index }
        if index + 1 < count { return index + 1 }
        return mode == .off ? nil : 0
    }
}

public struct LoopableSelection: Equatable, Sendable {
    public static let minTracks = 2
    public let eligible: [UUID], total: Int, unloopable: Int, withoutLoop: Int
    public var enough: Bool { eligible.count >= Self.minTracks }
    public var summary: String {
        if total == 0 { return "There are no songs here." }
        if eligible.isEmpty { return "None of these \(total) songs has a seamless loop yet\(unloopable > 0 ? " (\(unloopable) marked unloopable)" : ""). Analyse them in Seamless › Library scan." }
        if !enough { return "Only one of these \(total) songs has a seamless loop; at least \(Self.minTracks) are needed to shuffle." }
        let parts = [withoutLoop > 0 ? "\(withoutLoop) without a loop" : nil, unloopable > 0 ? "\(unloopable) marked unloopable" : nil].compactMap { $0 }
        return "\(eligible.count) of \(total) songs can loop seamlessly" + (parts.isEmpty ? "." : " (\(parts.joined(separator: ", ")) left out).")
    }
}

public enum LoopableShuffle {
    public struct Candidate: Sendable {
        public let trackId: UUID, unloopable: Bool, hasValidLoop: Bool, available: Bool
        public init(trackId: UUID, unloopable: Bool, hasValidLoop: Bool, available: Bool = true) {
            self.trackId = trackId; self.unloopable = unloopable; self.hasValidLoop = hasValidLoop; self.available = available
        }
    }
    /// Never includes unanalysed tracks, tracks without a valid loop, or unloopable ones.
    public static func select(_ candidates: [Candidate]) -> LoopableSelection {
        var seen = Set<UUID>()
        let avail = candidates.filter { $0.available && seen.insert($0.trackId).inserted }
        return LoopableSelection(eligible: avail.filter { !$0.unloopable && $0.hasValidLoop }.map(\.trackId), total: avail.count,
                                 unloopable: avail.filter(\.unloopable).count, withoutLoop: avail.filter { !$0.unloopable && !$0.hasValidLoop }.count)
    }
}
