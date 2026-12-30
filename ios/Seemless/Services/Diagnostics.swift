import Foundation
import MetricKit
import UIKit
import SeemlessCore

/// Collects what is needed to find out why Seemless crashed or slowed down: a small log of technical events,
/// the app's state a moment ago, and the reports iOS itself delivers through MetricKit. Everything stays on
/// the device until the user shares a report.
///
/// An app cannot catch every fatal crash (iOS ends it without warning when memory runs out, for example).
/// What can be known: the last state written before it vanished, and iOS's own report, which arrives on a
/// later launch, when iOS decides to deliver it, or not at all.
final class Diagnostics: NSObject, ObservableObject, MXMetricManagerSubscriber {
    static let shared = Diagnostics(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SeemlessDiagnostics", isDirectory: true))

    let log: DiagnosticLog
    private let reports: URL
    /// Describes the app right now (set once the player exists). Main thread.
    var state: (() -> DiagnosticState)?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// Reports kept from iOS, newest first.
    @Published private(set) var systemReports: [SystemReport] = []

    struct SystemReport: Identifiable, Equatable {
        /// File name without extension; begins with the time it arrived.
        let id: String
        let summary: String
        let file: URL
    }

    init(directory: URL) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        log = DiagnosticLog(directory: directory, appVersion: version, system: "iOS \(UIDevice.current.systemVersion), \(Diagnostics.model)")
        reports = directory.appendingPathComponent("iOS", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        loadReports()
    }

    /// Hardware name such as "iPhone13,4".
    private static var model: String {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }

    // MARK: observing

    func start(state: @escaping () -> DiagnosticState) {
        self.state = state
        Stalls.shared.start()
        MXMetricManager.shared.add(self)
        log.record(.app, "launched", detail: log.previous.map { "previous run ended \($0.ending.rawValue)" })
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ text: String, _ category: DiagnosticEvent.Category = .app) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.log.record(category, text)
                self?.touch()
            })
        }
        on(UIApplication.didBecomeActiveNotification, "on screen")
        on(UIApplication.didEnterBackgroundNotification, "in the background")
        on(UIApplication.didReceiveMemoryWarningNotification, "memory warning", .system)
        on(.NSProcessInfoPowerStateDidChange, "Low Power Mode changed", .system)
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.record(.system, "temperature changed", detail: "\(ResourceGovernor.level(ProcessInfo.processInfo.thermalState))")
            self?.touch()
        })
        observers.append(nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.log.endNormally() })
        // the state is also written while nothing happens, so memory growth during a long song is visible
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.touch() }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        touch()
    }

    /// Writes the present state. Main thread.
    func touch() { if let s = state?() { log.update(s) } }

    /// Memory iOS counts against the app, in MB.
    static var memoryMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    // MARK: MetricKit

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads { store(p.jsonRepresentation(), kind: "daily", summary: "Daily measurements") }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads { store(p.jsonRepresentation(), kind: "diagnostic", summary: Self.summary(p)) }
    }

    private static func summary(_ p: MXDiagnosticPayload) -> String {
        var lines: [String] = []
        for c in p.crashDiagnostics ?? [] {
            var l = "Crash in version \(c.applicationVersion)"
            if let s = c.signal { l += ", signal \(s)" }
            if let t = c.exceptionType { l += ", exception \(t)" }
            if let r = c.terminationReason { l += ", reason \(r)" }
            lines.append(l)
        }
        for h in p.hangDiagnostics ?? [] { lines.append("Not responding for \(h.hangDuration.converted(to: .seconds).value.rounded()) s") }
        for c in p.cpuExceptionDiagnostics ?? [] { lines.append("High processor use: \(c.totalCPUTime.converted(to: .seconds).value.rounded()) s") }
        for d in p.diskWriteExceptionDiagnostics ?? [] { lines.append("Many disk writes: \(d.totalWritesCaused.converted(to: .megabytes).value.rounded()) MB") }
        return lines.isEmpty ? "Report without details" : lines.joined(separator: "\n")
    }

    /// Called by iOS on any thread.
    func store(_ json: Data, kind: String, summary: String) {
        let name = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(4))-\(kind)"
        try? json.write(to: reports.appendingPathComponent(name + ".json"), options: .atomic)
        try? Data(summary.utf8).write(to: reports.appendingPathComponent(name + ".txt"), options: .atomic)
        log.record(.system, "report from iOS", detail: kind)
        DispatchQueue.main.async { self.loadReports() }
    }

    /// Lists the stored reports; only the newest ten of each kind are kept.
    private func loadReports() {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: reports.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted(by: >)
        var kept: [SystemReport] = [], count: [String: Int] = [:]
        for n in names {
            let id = String(n.dropLast(5)), kind = String(id.split(separator: "-").last ?? "")
            let json = reports.appendingPathComponent(n), text = reports.appendingPathComponent(id + ".txt")
            count[kind, default: 0] += 1
            if count[kind, default: 0] > 10 { try? fm.removeItem(at: json); try? fm.removeItem(at: text); continue }
            kept.append(SystemReport(id: id, summary: (try? String(contentsOf: text, encoding: .utf8)) ?? kind, file: json))
        }
        systemReports = kept
    }

    // MARK: report

    func reportText(library: [String]) -> String {
        touch()
        return DiagnosticReport.text(current: log.current, previous: log.previous, events: log.recent, systemReports: systemReports.map(\.summary), library: library, now: Date())
    }

    /// Files for the share sheet: the report as text, and iOS's own reports.
    func exportFiles(library: [String]) throws -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SeemlessReport", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmm"
        let file = dir.appendingPathComponent("Seemless-report-\(f.string(from: Date())).txt")
        try Data(reportText(library: library).utf8).write(to: file, options: .atomic)
        return [file] + systemReports.map(\.file)
    }

    func clear() {
        log.clear()
        for r in systemReports {
            try? FileManager.default.removeItem(at: r.file)
            try? FileManager.default.removeItem(at: r.file.deletingPathExtension().appendingPathExtension("txt"))
        }
        systemReports = []
    }
}
