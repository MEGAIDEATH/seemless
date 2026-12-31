import Foundation

/// Finds beats in the spectrum the visualiser already computes (no extra audio analysis, nothing in the
/// audio render callback): the rise of bass energy from one frame to the next (spectral flux) is compared
/// with its own recent average; a rise well above it, at least 0.22 s after the last one, is a beat. Each
/// beat sets the pulse to between 0.6 and 1, which then falls away within about a third of a second, so
/// the artwork visibly kicks on the beat and settles between beats. Paused: the pulse fades to rest.
public struct BeatPulse: Sendable {
    public private(set) var value: Double = 0
    /// `value` with a soft attack of about 0.07 s, for a cover that swells with the beat instead of jumping.
    public private(set) var shown: Double = 0
    public private(set) var beats = 0
    private var previousLow: Double = 0
    private var flux: [Double] = []
    private var sinceBeat: Double = 10
    /// Bass bands used (of the analyser's bands, lowest first).
    let lowBands: Int
    let decay: Double
    let refractory: Double

    public init(lowBands: Int = 6, decay: Double = 0.11, refractory: Double = 0.22) {
        self.lowBands = lowBands; self.decay = decay; self.refractory = refractory
    }

    /// One frame: `levels` are the analyser's band levels (0…1), `dt` the seconds since the last frame.
    @discardableResult
    public mutating func step(levels: [Float], dt: Double, playing: Bool) -> Double {
        let v = find(levels: levels, dt: dt, playing: playing)
        let rise: Double = 1 - exp(-min(max(dt, 0.001), 0.25) / 0.025)
        shown = v > shown ? shown + (v - shown) * rise : v
        return v
    }

    private mutating func find(levels: [Float], dt: Double, playing: Bool) -> Double {
        let dt = min(max(dt, 0.001), 0.25)
        value *= exp(-dt / decay)
        sinceBeat += dt
        guard playing, !levels.isEmpty else { previousLow = 0; flux.removeAll(keepingCapacity: true); return value }
        let n = min(lowBands, levels.count)
        let low = Double(levels.prefix(n).reduce(0, +)) / Double(n)
        let rise = max(0, low - previousLow)
        previousLow = low
        // about one second of history (at 30 to 40 frames a second)
        let mean = flux.isEmpty ? 0 : flux.reduce(0, +) / Double(flux.count)
        let sd = flux.count < 2 ? 0 : sqrt(flux.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(flux.count))
        let threshold = max(mean + 1.6 * sd, 0.025)
        if flux.count >= 8, rise > threshold, sinceBeat >= refractory {
            let strength = min(1, (rise - threshold) / max(threshold, 0.02))
            value = max(value, 0.6 + 0.4 * strength)
            sinceBeat = 0
            beats += 1
        }
        flux.append(rise)
        if flux.count > 36 { flux.removeFirst(flux.count - 36) }
        return value
    }
}

/// The ribbons of the Aurora Flow background: positions only (drawing is the app's), so the motion can be
/// tested and stays cheap: three to four ribbons, each a few control points moving on slow sine paths.
public enum AuroraFlow {
    public struct Ribbon: Equatable, Sendable {
        /// Control points, x and y in 0…1 of the view, left to right.
        public var points: [(x: Double, y: Double)]
        /// Thickness as a share of the view's height.
        public var thickness: Double
        /// Opacity 0…1.
        public var opacity: Double
        public var colorIndex: Int
        public static func == (a: Ribbon, b: Ribbon) -> Bool {
            a.thickness == b.thickness && a.opacity == b.opacity && a.colorIndex == b.colorIndex
                && a.points.count == b.points.count && zip(a.points, b.points).allSatisfy { $0.x == $1.x && $0.y == $1.y }
        }
    }

    /// `t`: seconds; `bass`: 0…1 recent bass energy (a gentle swell, never a flash).
    public static func ribbons(t: Double, bass: Double, count: Int = 4) -> [Ribbon] {
        let b = min(max(bass, 0), 1)
        return (0..<count).map { i in
            let fi = Double(i)
            let speed = 0.045 + 0.012 * fi
            let baseY = 0.22 + 0.17 * fi
            let points = (0...6).map { k -> (x: Double, y: Double) in
                let x = Double(k) / 6
                let wave = 0.07 * sin(t * speed * 6.2832 + x * 3.1 + fi * 1.7) + 0.035 * sin(t * speed * 2.9 + x * 7.3 + fi)
                return (x: x, y: baseY + wave)
            }
            return Ribbon(points: points, thickness: 0.16 + 0.04 * sin(t * 0.07 + fi) + 0.05 * b,
                          opacity: 0.42 + 0.12 * sin(t * 0.05 + fi * 2) + 0.18 * b, colorIndex: i % 3)
        }
    }
}
