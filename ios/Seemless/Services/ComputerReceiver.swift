import UIKit
import Combine
import Network
#if canImport(ActivityKit)
import ActivityKit
#endif
import SeemlessCore

/// "Receive from Computer": Seemless answers a browser on the same Wi-Fi and takes ZIP files and songs from it
/// (`ReceiverConnection` has the rules). Nothing goes over the internet. It goes on when the iPhone is locked or
/// another app is used (`KeepRunning`), and shows how far it is on the lock screen. It ends by itself: a minute and a half after
/// the last song when the page was closed, ten minutes after it while Seemless is in the background.
final class ComputerReceiver: ObservableObject {
    struct Item: Identifiable {
        let id: String
        let name: String
        var status: ReceiverConnection.Status
    }
    struct Arriving: Equatable { var name: String; var fraction: Double }

    /// What to type into the browser; nil without Wi-Fi.
    @Published private(set) var address: String?
    @Published private(set) var arriving: Arriving?
    @Published private(set) var items: [Item] = []
    @Published private(set) var problem: String?

    private let importer: ArchiveImportService
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SeemlessReceived", isDirectory: true)
    private let queue = DispatchQueue(label: "Seemless receiver")
    // the rest is used on the queue only
    private var listener: NWListener?
    private var open: [ObjectIdentifier: (connection: NWConnection, state: ReceiverConnection)] = [:]
    private var statuses: [String: ReceiverConnection.Status] = [:]
    private var port: UInt16 = 0
    private var lastShown = Date.distantPast

    /// The user has the page in front of them.
    private var pageOpen = false
    private var running = false
    private var inBackground = false
    private var lastBusy = Date()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var bag: Set<AnyCancellable> = []

    var isBusy: Bool { arriving != nil || items.contains { [.waiting, .importing].contains($0.status.state) } }

    init(importer: ArchiveImportService) {
        self.importer = importer
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.showActivity(starting: true) },
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.inBackground = true; self?.lastBusy = Date(); self?.check() },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in self?.inBackground = false; self?.check() },
        ]
        // after the change was made
        objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.check() }.store(in: &bag)
        // what an earlier session could not finish (nothing of it is being imported any more)
        if importer.progress == nil { try? FileManager.default.removeItem(at: folder) }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver); timer?.invalidate(); listener?.cancel(); open.values.forEach { $0.state.abandon(); $0.connection.cancel() } }

    // MARK: the page, and what happens without it

    func pageAppeared() {
        pageOpen = true
        if !running { items = [] }
        start()
    }
    /// What is arriving or being added is finished; then nothing listens any more.
    func pageClosed() { pageOpen = false; if isBusy { lastBusy = Date() } else { stop() } }

    /// Also after returning to Seemless, in case iOS ended it meanwhile.
    func start() {
        running = true; lastBusy = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
        queue.async { if self.listener == nil { self.listen([8080, 8090, 0]) } }
    }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        endActivity()
        KeepRunning.shared.stop()
        queue.async { self.close() }
    }

    /// Decides whether to go on, and keeps iOS from putting Seemless to sleep while it does.
    private func check() {
        guard running else { return }
        // a file that stopped arriving (the computer went away) does not keep Seemless awake
        if isBusy, arriving == nil { lastBusy = Date() }
        let quiet = Date().timeIntervalSince(lastBusy)
        if (!pageOpen && quiet > 90) || (inBackground && quiet > 600) { stop(); return }
        if inBackground, AppModel.shared.player?.isPlaying != true { KeepRunning.shared.start() } else if !inBackground { KeepRunning.shared.stop() }
        showActivity(starting: false)
    }

    // MARK: lock screen

    private var activityStarted = false
    private var activityShown: (text: String, at: Date) = ("", .distantPast)

    /// iOS lets an app start a Live Activity only while it is in front: when the first file arrives, or when Seemless is left.
    private func showActivity(starting: Bool) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *), running, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = activityState()
        if !activityStarted {
            guard starting || isBusy, !inBackground else { return }
            for a in Activity<ReceivingAttributes>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
            activityStarted = (try? Activity.request(attributes: ReceivingAttributes(startedAt: Date()), content: ActivityContent(state: state, staleDate: nil), pushType: nil)) != nil
            return
        }
        // not more than one update a second, and none that says the same
        let text = "\(state.step.rawValue)|\(state.name)|\(state.detail)|\(Int((state.fraction ?? 0) * 100))"
        guard text != activityShown.text, Date().timeIntervalSince(activityShown.at) >= 1 || state.step == .done else { return }
        activityShown = (text, Date())
        for a in Activity<ReceivingAttributes>.activities { Task { await a.update(ActivityContent(state: state, staleDate: nil)) } }
        #endif
    }

    private func endActivity() {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *), activityStarted else { return }
        activityStarted = false; activityShown = ("", .distantPast)
        let last = ActivityContent(state: activityState(), staleDate: nil), stay = !items.isEmpty
        for a in Activity<ReceivingAttributes>.activities { Task { await a.end(last, dismissalPolicy: stay ? .after(Date().addingTimeInterval(1800)) : .immediate) } }
        #endif
    }

    #if canImport(ActivityKit)
    @available(iOS 16.1, *)
    func activityState() -> ReceivingAttributes.ContentState {
        let waiting = items.filter { $0.status.state == .waiting }.count, more = waiting > 0 ? ", \(waiting) more file\(waiting == 1 ? "" : "s") waiting" : ""
        if let a = arriving { return .init(step: .arriving, name: a.name, detail: "Arriving from your computer" + more, fraction: a.fraction) }
        if let i = items.first(where: { $0.status.state == .importing }) {
            let s = i.status
            return .init(step: .adding, name: i.name, detail: s.total > 0 ? "Adding song \(min(s.done + 1, s.total)) of \(s.total)\(more)" : "Adding" + more, fraction: s.total > 0 ? Double(s.done) / Double(s.total) : nil)
        }
        if waiting > 0 { return .init(step: .adding, name: items.last { $0.status.state == .waiting }?.name ?? "", detail: "Waiting", fraction: nil) }
        guard let last = items.first else { return .init(step: .waiting, name: "Ready to Receive", detail: address.map { "Open \($0) on your computer" } ?? "Waiting for your computer", fraction: nil) }
        let failed = items.filter { $0.status.state == .failed }.count
        if items.count == 1 { return .init(step: failed > 0 ? .problem : .done, name: last.name, detail: last.status.text, fraction: nil) }
        return .init(step: failed == items.count ? .problem : .done, name: "\(items.count) files received", detail: failed > 0 ? "\(failed) could not be added" : last.status.text, fraction: nil)
    }
    #endif

    private func close() {
        listener?.stateUpdateHandler = nil
        listener?.cancel(); listener = nil
        for o in open.values { o.state.abandon(); o.connection.cancel() }
        open = [:]
        DispatchQueue.main.async { self.address = nil; self.arriving = nil }
    }

    private func listen(_ ports: [UInt16]) {
        guard let p = ports.first else {
            DispatchQueue.main.async { self.problem = "Seemless could not start receiving. Close this page and open it again." }
            return
        }
        let how = NWParameters.tcp
        how.allowLocalEndpointReuse = true
        how.prohibitedInterfaceTypes = [.cellular]
        guard let l = try? NWListener(using: how, on: NWEndpoint.Port(rawValue: p) ?? .any) else { listen(Array(ports.dropFirst())); return }
        listener = l
        l.stateUpdateHandler = { [weak self, weak l] s in
            guard let self, let l, self.listener === l else { return }
            switch s {
            case .ready: self.port = l.port?.rawValue ?? p; self.showAddress()
            case .failed: l.cancel(); self.listener = nil; self.listen(Array(ports.dropFirst()))
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
    }

    private func showAddress() {
        let a = Self.localAddress().map { "http://\($0):\(port)" }
        DispatchQueue.main.async { self.address = a; self.problem = nil }
    }
    /// Wi-Fi may have been joined since.
    func refreshAddress() { queue.async { if self.listener != nil, self.port != 0 { self.showAddress() } } }

    /// Used by the tests, which talk to this machine.
    var localPort: UInt16 { queue.sync { port } }

    private func accept(_ c: NWConnection) {
        guard open.count < 12 else { c.cancel(); return }
        let key = ObjectIdentifier(c)
        let s = ReceiverConnection(folder: folder, freeSpace: { ArchiveImportService.freeSpace() })
        open[key] = (c, s)
        c.stateUpdateHandler = { [weak self] st in
            switch st { case .failed, .cancelled: self?.forget(key); default: break }
        }
        c.start(queue: queue)
        read(c, s)
        // a browser opens spare connections and says nothing on them
        queue.asyncAfter(deadline: .now() + 60) { [weak c, weak s] in if let s, s.expected == 0 { c?.cancel() } }
    }

    private func forget(_ key: ObjectIdentifier) {
        guard let o = open.removeValue(forKey: key) else { return }
        let wasArriving = o.state.arriving != nil
        o.state.abandon()
        if wasArriving { DispatchQueue.main.async { self.arriving = nil } }
    }

    private func read(_ c: NWConnection, _ s: ReceiverConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 512 << 10) { [weak self] d, _, done, error in
            guard let self else { return }
            if let d, !d.isEmpty {
                let step = s.receive(d)
                self.showArriving(s)
                switch step {
                case .more: break
                case .answer(let a): self.answer(c, a); return
                case .question(let id): self.answer(c, ReceiverConnection.status(self.statuses[id] ?? .init(.unknown))); return
                case .file(let f): self.answer(c, ReceiverConnection.accepted(self.take(f))); return
                }
            }
            if done || error != nil { c.cancel() } else { self.read(c, s) }
        }
    }

    private func answer(_ c: NWConnection, _ d: Data) {
        c.send(content: d, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            // closing at once could cut the answer off
            self?.queue.asyncAfter(deadline: .now() + 1) { c.cancel() }
        })
    }

    private func showArriving(_ s: ReceiverConnection) {
        guard let n = s.arriving, Date().timeIntervalSince(lastShown) > 0.2 else { return }
        lastShown = Date()
        let a = Arriving(name: n, fraction: Double(s.received) / Double(max(s.expected, 1)))
        DispatchQueue.main.async { self.lastBusy = Date(); self.arriving = a }
    }

    private func take(_ f: ReceiverConnection.File) -> String {
        let id = UUID().uuidString
        statuses[id] = .init(.waiting)
        DispatchQueue.main.async {
            self.arriving = nil
            self.items.insert(Item(id: id, name: f.name, status: .init(.waiting)), at: 0)
            self.importer.add(f.url, named: f.name, removeAfter: false, progress: { p in
                self.set(id, .init(.importing, done: p.done, total: p.total))
            }, done: { r in
                // the computer has the original
                try? FileManager.default.removeItem(at: f.url)
                switch r {
                case .success(let o):
                    let first = o.problems.first.map { " " + $0 } ?? ""
                    self.set(id, .init(o.added + o.known > 0 ? .done : .failed, text: (o.stopped ? "Stopped. " : "") + o.text + first))
                case .failure(let e): self.set(id, .init(.failed, text: e.localizedDescription))
                }
            })
        }
        return id
    }

    private func set(_ id: String, _ s: ReceiverConnection.Status) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].status = s }
        queue.async { self.statuses[id] = s }
    }

    /// This iPhone's address on the Wi-Fi (or on its own hotspot).
    static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee, flags = Int32(bitPattern: i.ifa_flags)
            guard let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let s = String(cString: host)
            if !s.hasPrefix("169.254.") { found.append((String(cString: i.ifa_name), s)) }
        }
        return (found.first { $0.name.hasPrefix("en") } ?? found.first { $0.name.hasPrefix("bridge") })?.address
    }
}
