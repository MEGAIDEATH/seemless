import Foundation
import UIKit
import Combine
import SeemlessCore

/// Watches the device's temperature and memory, and holds optional work back when it has to.
/// Playback never depends on it: the music goes on whatever the level is.
final class ResourceGovernor: ObservableObject {
    static let shared = ResourceGovernor()

    /// The one queue for everything that decodes whole files (loop detection, loudness, AutoMix analysis).
    let work: BackgroundWorkQueue
    @Published private(set) var thermal: ThermalLevel
    /// iOS asked for memory back: caches and decoded animations are released.
    let memoryWarning = PassthroughSubject<Void, Never>()
    private var observers: [NSObjectProtocol] = []

    var policy: ResourcePolicy { ResourcePolicy(thermal: thermal) }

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
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Also called by tests, which cannot heat the simulator.
    func apply(_ level: ThermalLevel) {
        guard level != thermal else { return }
        thermal = level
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
