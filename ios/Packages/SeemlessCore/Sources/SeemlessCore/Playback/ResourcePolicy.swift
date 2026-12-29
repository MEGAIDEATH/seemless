import Foundation

/// How hot the device is (mirrors `ProcessInfo.ThermalState`, which Linux does not have).
public enum ThermalLevel: Int, Comparable, CaseIterable, Sendable {
    case nominal, fair, serious, critical
    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }
}

/// What optional work may do at a thermal level. Playback itself is never part of this.
public struct ResourcePolicy: Equatable, Sendable {
    public var thermal: ThermalLevel
    /// The user's Battery Saver: only what they ask for themselves is done.
    public var batterySaver: Bool
    public init(thermal: ThermalLevel, batterySaver: Bool = false) { self.thermal = thermal; self.batterySaver = batterySaver }

    /// Automatic analysis: held back when serious, stopped when critical.
    public var backgroundWork: BackgroundWorkQueue.Mode {
        switch thermal { case .nominal, .fair: return batterySaver ? .deferred : .normal; case .serious: return .deferred; case .critical: return .stopped }
    }
    /// Recomputing mixes, downloading artist information.
    public var allowsDeferrable: Bool { thermal < .serious && !batterySaver }
}

/// How an animated artwork file is decoded so that its frames fit a fixed amount of memory.
public enum AnimationBudget {
    public static let bytes = 40 * 1024 * 1024

    /// Smaller frames come first; only below `minPixel` are frames dropped from the end.
    public static func plan(frames: Int, maxPixel: Int, budget: Int = bytes, minPixel: Int = 200, maxFrames: Int = 120) -> (frames: Int, pixel: Int) {
        let count = min(max(frames, 1), maxFrames)
        let floor = min(minPixel, maxPixel)
        let fitting = Int((Double(budget) / Double(4 * count)).squareRoot())
        if fitting >= maxPixel { return (count, maxPixel) }
        if fitting >= floor { return (count, fitting) }
        return (min(count, max(budget / (4 * floor * floor), 1)), floor)
    }
}
