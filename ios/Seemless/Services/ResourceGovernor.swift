import Foundation
import UIKit
import Combine
import SeemlessCore

/// Whether Battery Saver is on, for code on any thread. Every online request of Seemless asks here first.
enum BatterySaver {
    private static let lock = NSLock()
    private static var on = false
    static var isOn: Bool { lock.lock(); defer { lock.unlock() }; return on }
    fileprivate static func set(_ v: Bool) { lock.lock(); on = v; lock.unlock() }

    struct Offline: LocalizedError {
        var errorDescription: String? { "Battery Saver is on, so Seemless stays offline. Turn it off in your profile." }
    }
}

/// Watches the device's temperature and memory, and holds optional work back when it has to.
/// Playback never depends on it: the music goes on whatever the level is.
final class ResourceGovernor: ObservableObject {
    static let shared = ResourceGovernor()

    /// The one queue for everything that decodes whole files (loop detection, loudness, AutoMix analysis).
    let work: BackgroundWorkQueue
    @Published private(set) var thermal: ThermalLevel
    /// Battery Saver, as set in Account (see `BatterySaver`).
    @Published private(set) var batterySaver = false
    /// Nobody can see the app; only the music goes on.
    @Published private(set) var inBackground = false
    /// Whether things that are only for the eye (mixes, lists, numbers) may be worked out now.
    var allowsUnseenWork: Bool { !inBackground && policy.allowsDeferrable }
    /// iOS asked for memory back: caches and decoded animations are released.
    let memoryWarning = PassthroughSubject<Void, Never>()
    private var observers: [NSObjectProtocol] = []

    var policy: ResourcePolicy { ResourcePolicy(thermal: thermal, batterySaver: batterySaver) }

    init(work: BackgroundWorkQueue = BackgroundWorkQueue()) {
        self.work = work
        thermal = Self.level(ProcessInfo.processInfo.thermalState)
        work.setMode(ResourcePolicy(thermal: thermal).backgroundWork)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.apply(Self.level(ProcessInfo.processInfo.thermalState))
        })
        observers.append(nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            self?.memoryWarning.send()
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.setInBackground(true) })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in self?.setInBackground(false) })
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Also called by tests, which cannot heat the simulator.
    func apply(_ level: ThermalLevel) {
        guard level != thermal else { return }
        thermal = level
        work.setMode(policy.backgroundWork)
    }

    /// Also called by tests.
    func setInBackground(_ on: Bool) {
        guard on != inBackground else { return }
        inBackground = on
        work.setHoldsScans(on)
    }

    /// Long lookups wait here while the iPhone is hot.
    @MainActor func untilCool() async {
        while thermal >= .serious, !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000_000) }
    }

    func setBatterySaver(_ on: Bool) {
        BatterySaver.set(on)
        guard on != batterySaver else { return }
        batterySaver = on
        work.setMode(policy.backgroundWork)
    }

    static func level(_ s: ProcessInfo.ThermalState) -> ThermalLevel {
        switch s {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }
}
