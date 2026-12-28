import Foundation
import UIKit
import Combine
import BackgroundTasks
import UserNotifications
import SeemlessCore

/// Runs the download queue: starts transfers with iOS's background session, keeps them across pauses,
/// lost connections and restarts of the app, and hands finished files to `MusicFileImporter`. The rules
/// about order, retries and recovery are in `DownloadQueue` (core). Used on the main thread; it shares
/// nothing with playback but the library a finished song is added to.
final class DownloadQueueManager: NSObject, ObservableObject {
    static let sessionId = "io.github.megaideath.seemless.downloads"

    @Published private(set) var queue: DownloadQueue
    /// What was downloaded so far; clearing the Completed list leaves it alone.
    @Published private(set) var history: DownloadHistory
    let meter = DownloadMeter()

    /// Songs fetched at once.
    var foregroundLimit = 3
    /// iOS goes on alone while the app is suspended, so it is handed more for that time. It may put off what an
    /// app hands over that has left the screen already, so the first ones go to it a moment earlier.
    var leavingLimit = 20
    var backgroundLimit = 100
    /// Storage that is never used up by downloads.
    static let reserve: Int64 = 300_000_000

    private let library: LibraryModel
    private let folder: URL
    private var staging: URL { folder.appendingPathComponent("Incoming", isDirectory: true) }
    private var resumeFolder: URL { folder.appendingPathComponent("Paused", isDirectory: true) }
    private var queueFile: URL { folder.appendingPathComponent("queue.json") }
    private let freeSpace: () -> Int64
    /// ISRC, label, writers and so on for a song; waits for the answer. Only called on `importQueue`.
    private let credits: (CatalogueItem) -> SongCredits?
    private var temperature: AnyCancellable?
    private let delegateQueue = OperationQueue()
    private let importQueue = DispatchQueue(label: "Seemless download import", qos: .utility)
    private let fileQueue = DispatchQueue(label: "Seemless download queue file", qos: .utility)
    private var session: URLSession!
    /// Whether transfers go on while the app is suspended.
    var usesBackgroundSession = false
    /// iOS's background service refused to work: transfers run inside the app until the next start.
    private(set) var onlyWhileOpen = false
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    /// Paused a moment ago; iOS is still handing over what can be continued.
    private var stopping: Set<UUID> = []
    private var ready = false
    private enum Place { case onScreen, leaving, away }
    private var place = Place.away
    private var importsRunning = 0
    /// Given by iOS when it wakes the app for finished downloads; called when everything is imported.
    private var systemAnswer: (() -> Void)?
    private var systemEventsDone = false
    private var wake: DispatchWorkItem?
    private var saving = false
    private var observers: [NSObjectProtocol] = []
    /// The last covers, so an album's picture is fetched once. Only used on `importQueue`.
    private var covers: [URL: Data] = [:]

    /// `configuration`: tests use an ordinary session; the app the background session.
    init(library: LibraryModel, configuration: URLSessionConfiguration? = nil, freeSpace: (() -> Int64)? = nil, credits: @escaping (CatalogueItem) -> SongCredits? = { _ in nil }) {
        self.credits = credits
        self.library = library
        folder = library.store.directory.appendingPathComponent("Downloads", isDirectory: true)
        self.freeSpace = freeSpace ?? { DownloadQueueManager.availableStorage(library.store.directory) }
        queue = DownloadQueueFile.load(library.store.directory.appendingPathComponent("Downloads/queue.json"))
        history = DownloadHistory.load(library.store.directory.appendingPathComponent("Downloads/history.json"))
        super.init()
        for d in [folder, staging, resumeFolder] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        delegateQueue.maxConcurrentOperationCount = 1
        let c = configuration ?? URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        if configuration == nil {
            c.isDiscretionary = false
            c.sessionSendsLaunchEvents = true
            c.timeoutIntervalForResource = 2 * 86_400
        }
        open(c)
        // everything iOS finished while the app was away is reported on `delegateQueue` first
        session.getAllTasks { [weak self] list in DispatchQueue.main.async { self?.recover(list) } }
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.leaving() },
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.enteredBackground() },
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.returned() },
        ]
        // cooler again: the queue goes on at its usual pace
        temperature = ResourceGovernor.shared.$thermal.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.pump() }
    }

    private func open(_ c: URLSessionConfiguration) {
        c.httpMaximumConnectionsPerHost = 2
        c.httpAdditionalHeaders = ["User-Agent": SeemlessClient.userAgent(version: OnlineSources.version)]
        c.urlCache = nil
        usesBackgroundSession = c.identifier != nil
        session = URLSession(configuration: c, delegate: self, delegateQueue: delegateQueue)
    }

    /// The background service answers every transfer with an error of its own when it cannot serve an app (seen
    /// with builds without a signature). Downloads then run inside the app until the next start.
    private static func serviceFailed(_ e: Error) -> Bool {
        let n = e as NSError
        return n.domain == NSURLErrorDomain && [NSURLErrorUnknown, NSURLErrorBackgroundSessionRequiresSharedContainer, NSURLErrorBackgroundSessionInUseByAnotherProcess].contains(n.code)
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// For tests: ends the session as a terminated app would lose it.
    func shutDown() { ready = false; wake?.cancel(); session.invalidateAndCancel(); saveNow() }

    static func availableStorage(_ url: URL) -> Int64 {
        if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return ((try? FileManager.default.attributesOfFileSystem(forPath: url.path))?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }
    var availableStorage: Int64 { freeSpace() }

    // MARK: what the user does

    /// `since`: when the plan was compared with the library. A song that came in after that is not fetched again.
    @discardableResult func add(_ entries: [DownloadPlan.Entry], since: Date? = nil) -> Int {
        var n = 0
        let newer = OwnedSongs(since.map { s in library.tracks.filter { $0.addedAt >= s } } ?? [])
        change { n = $0.add(entries.filter { newer.find($0.item) == nil }).count }
        pump()
        return n
    }

    func pause(_ id: UUID) {
        guard let i = queue[id], i.state == .downloading || i.state == .waiting else { return }
        stopTransfer(id)
        change { $0.pause(id) }
        pump()
    }
    func resume(_ id: UUID) { change { $0.resume(id) }; pump() }
    func retry(_ id: UUID) { change { $0.retry(id) }; pump() }
    func retryAll() { change { $0.retryAll() }; pump() }
    func pauseAll() {
        for i in queue.items where i.state == .downloading { stopTransfer(i.id) }
        change { $0.pauseAll() }
    }
    func resumeAll() { change { $0.resumeAll() }; pump() }

    /// Takes a download off the list. A song that is in the library already stays there.
    func remove(_ id: UUID) {
        guard queue[id]?.state != .importing else { return }
        if let t = tasks.removeValue(forKey: id) { t.cancel() }
        meter.end(id)
        clean(id)
        change { $0.remove(id) }
        pump()
    }
    func clearCompleted() { change { $0.clearCompleted() } }
    func clearHistory() { changeHistory { $0.clear() } }
    private func changeHistory(_ f: (inout DownloadHistory) -> Void) {
        f(&history)
        let h = history, u = folder.appendingPathComponent("history.json")
        fileQueue.async {
            do { try h.save(to: u) } catch { Diagnostics.shared.log.record(.background, "download history could not be saved", error: error) }
        }
    }
    func clearFailed() { for i in queue.failed { clean(i.id) }; change { $0.clearFailed() } }
    func moveUpcoming(from s: IndexSet, to d: Int) { change { $0.moveUpcoming(from: s, to: d) } }

    // MARK: the queue

    private func change(_ f: (inout DownloadQueue) -> Void) {
        var q = queue
        f(&q)
        guard q != queue else { return }
        queue = q
        save()
    }

    /// Changes close together are written once.
    private func save() {
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.saving else { return }
            self.saving = false
            let q = self.queue, u = self.queueFile
            self.fileQueue.async { Self.write(q, u) }
        }
    }
    private func saveNow() { saving = false; let q = queue, u = queueFile; fileQueue.sync { Self.write(q, u) } }
    private static func write(_ q: DownloadQueue, _ u: URL) {
        do { try DownloadQueueFile.save(q, to: u) } catch { Diagnostics.shared.log.record(.background, "download queue could not be saved", error: error) }
    }

    private func recover(_ list: [URLSessionTask]) {
        for case let t as URLSessionDownloadTask in list where t.state == .running || t.state == .suspended {
            if let id = Self.id(t), queue[id]?.isPending == true, tasks[id] == nil { tasks[id] = t } else { t.cancel() }
        }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? [])
        change { q in
            q.recover(running: Set(tasks.keys)) { id in library.track(id).map { ($0.format, $0.fileSize) } }
        }
        for (id, t) in tasks {
            // paused in the queue file but still running: the pause wins
            if let i = queue[id], i.state == .downloading { meter.begin(id, received: max(t.countOfBytesReceived, i.received), total: i.total) } else { t.cancel(); tasks[id] = nil }
        }
        ready = true
        // files that arrived while the app was away, or whose import was cut off
        var complete: [UUID] = []
        for f in files {
            let u = staging.appendingPathComponent(f)
            if f.hasSuffix(".part"), let id = UUID(uuidString: String(f.dropLast(5))), queue[id]?.isPending == true { complete.append(id); continue }
            if let id = UUID(uuidString: f), queue[id]?.isPending == true, MusicFileImporter.takeBack(u, to: stagedURL(id)) { complete.append(id) }
            try? FileManager.default.removeItem(at: u)
        }
        change { q in for id in complete { q.importing(id) } }   // all of them first, so that none is fetched again
        for id in complete { arrived(id) }
        for f in (try? FileManager.default.contentsOfDirectory(atPath: resumeFolder.path)) ?? [] where UUID(uuidString: f).flatMap({ queue[$0] })?.isPending != true {
            try? FileManager.default.removeItem(at: resumeFolder.appendingPathComponent(f))
        }
        switch UIApplication.shared.applicationState {
        case .active: returned()
        // started by iOS for finished downloads: the next ones go out before the app is suspended again
        case .background where systemEventsDone || systemAnswer != nil: pump()
        // opened by the user, it is on the screen in a moment
        default: DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.pump() }
        }
        finishSystemEvents()
    }

    func leaving() {
        place = .leaving
        pump()
    }
    func enteredBackground() {
        place = .away
        systemEventsDone = false
        for id in tasks.keys { note(id) }
        pump()
        saveNow()
    }
    /// Back on the screen: what iOS was handed for the time away and has not begun yet waits for its turn again.
    func returned() {
        place = .onScreen
        guard ready else { return }
        let running = queue.items.filter { $0.state == .downloading }
        let idle = running.filter { (meter.current($0.id)?.received ?? $0.received) == 0 }
        for i in idle.dropFirst(max(0, foregroundLimit - (running.count - idle.count))) {
            tasks.removeValue(forKey: i.id)?.cancel()
            meter.end(i.id)
            change { $0.startOver(i.id) }
        }
        pump()
    }

    private var limit: Int {
        // converting songs is work: a hot iPhone gets fewer of them, and none before it has cooled down
        switch ResourceGovernor.shared.thermal {
        case .critical: return 0
        case .serious: return 1
        default: break
        }
        guard usesBackgroundSession else { return foregroundLimit }
        switch place { case .onScreen: return foregroundLimit; case .leaving: return leavingLimit; case .away: return backgroundLimit }
    }

    /// Starts what may start now.
    private func pump() {
        guard ready else { return }
        // while the app is suspended nothing can be started, so iOS gets songs that wait for a retry too
        let alone = usesBackgroundSession && place != .onScreen
        while true {
            // a song that cannot even be started must not hold up the ones behind it
            let list = queue.next(limit: limit, now: alone ? .distantFuture : Date()).filter { !stopping.contains($0.id) }
            if list.isEmpty { break }
            for i in list { start(i) }
        }
        wake?.cancel(); wake = nil
        if let d = queue.nextRetry(), !alone {
            let w = DispatchWorkItem { [weak self] in self?.pump() }
            wake = w
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, d.timeIntervalSinceNow), execute: w)
        }
    }

    // MARK: transfers

    private func start(_ i: DownloadItem) {
        let id = i.id
        let size = DownloadPlan.estimate(i.item, i.candidate)
        // the file as it arrives and the AAC file made from it exist side by side for a moment
        let made = DownloadPlan.finishedSize(i.item, i.candidate)
        let running = queue.items.filter { $0.state == .downloading }.reduce(Int64(0)) { sum, r in
            sum + max(0, (r.total ?? DownloadPlan.estimate(r.item, r.candidate)) - (meter.current(r.id)?.received ?? r.received))
        }
        let resumeData = try? Data(contentsOf: resumeURL(id))
        let needed = max(0, size - (resumeData == nil ? 0 : i.received)) + made
        guard freeSpace() - running - needed > Self.reserve else {
            change { $0.started(id); $0.failed(id, .storage(neededBytes: needed + Self.reserve)) }
            Diagnostics.shared.log.record(.background, "download stopped", detail: "storage")
            return
        }
        guard let url = URL(string: i.candidate.url), url.scheme == "https" || url.host == "localhost" else {
            change { $0.started(id); $0.failed(id, .gone) }
            return
        }
        let t: URLSessionDownloadTask
        if let resumeData {
            t = session.downloadTask(withResumeData: resumeData)
            t.taskDescription = id.uuidString + ":r"
            try? FileManager.default.removeItem(at: resumeURL(id))
        } else {
            t = session.downloadTask(with: URLRequest(url: url, timeoutInterval: 60))
            t.taskDescription = id.uuidString
        }
        t.countOfBytesClientExpectsToSend = 1_000
        t.countOfBytesClientExpectsToReceive = size
        if let d = i.retryAt, d > Date() { t.earliestBeginDate = d }
        tasks[id] = t
        change { $0.started(id) }
        meter.begin(id, received: resumeData == nil ? 0 : i.received, total: i.total)
        t.resume()
    }

    /// Stops a transfer and keeps what arrived, if the server can go on from there.
    private func stopTransfer(_ id: UUID) {
        guard let t = tasks.removeValue(forKey: id) else { return }
        note(id)
        let bytes = queue[id]?.received ?? 0
        meter.end(id)
        stopping.insert(id)
        t.cancel(byProducingResumeData: { [weak self] data in
            DispatchQueue.main.async {
                guard let self else { return }
                self.stopping.remove(id)
                guard self.queue[id]?.isPending == true else { return }
                let kept = data.map { (try? $0.write(to: self.resumeURL(id), options: .atomic)) != nil } ?? false
                self.change { $0.paused(id, kept: kept ? bytes : 0) }
                self.pump()
            }
        })
    }

    /// Copies the meter's numbers into the queue, where they are kept.
    private func note(_ id: UUID) {
        guard let r = meter.current(id) else { return }
        change { $0.progress(id, received: r.received, total: r.total, resumable: r.resumable) }
    }

    private func resumeURL(_ id: UUID) -> URL { resumeFolder.appendingPathComponent(id.uuidString) }
    private func stagedURL(_ id: UUID) -> URL { staging.appendingPathComponent(id.uuidString + ".part") }
    private func clean(_ id: UUID) {
        for u in [resumeURL(id), stagedURL(id), staging.appendingPathComponent(id.uuidString, isDirectory: true)] { try? FileManager.default.removeItem(at: u) }
    }
    private static func id(_ t: URLSessionTask) -> UUID? { t.taskDescription.flatMap { UUID(uuidString: String($0.prefix(36))) } }

    private func ended(_ id: UUID, _ f: DownloadFailure, resumeData: Data? = nil) {
        tasks[id] = nil
        note(id)
        meter.end(id)
        let kept = f.passing && resumeData.map { (try? $0.write(to: resumeURL(id), options: .atomic)) != nil } ?? false
        change { $0.failed(id, f, keepsData: kept) }
        if !kept { clean(id) }
        Diagnostics.shared.log.record(.network, "download failed", detail: Self.kind(f))
        pump()
    }

    /// For the diagnostic log: what went wrong, without any name.
    private static func kind(_ f: DownloadFailure) -> String {
        switch f {
        case .server(let c): return "server \(c)"
        case .other, .importFailed: return "import"
        default: return String(describing: f).components(separatedBy: "(")[0]
        }
    }

    static func failure(_ e: Error) -> DownloadFailure {
        let n = e as NSError
        if n.domain == NSPOSIXErrorDomain && n.code == Int(ENOSPC) || n.domain == NSCocoaErrorDomain && n.code == NSFileWriteOutOfSpaceError { return .storage(neededBytes: reserve) }
        guard n.domain == NSURLErrorDomain else { return .other(e.localizedDescription) }
        switch URLError.Code(rawValue: n.code) {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
             .internationalRoamingOff, .callIsActive, .backgroundSessionWasDisconnected, .cancelled: return .offline
        case .cannotWriteToFile, .cannotCreateFile: return .storage(neededBytes: reserve)
        case .badServerResponse, .cannotParseResponse, .zeroByteResource: return .server(502)
        default: return .other("\(e.localizedDescription) (\(n.code))")
        }
    }

    // MARK: import

    /// A complete file is in the staging folder.
    private func arrived(_ id: UUID) {
        guard ready else { return }   // `recover` finds the file
        tasks.removeValue(forKey: id)?.cancel()
        meter.end(id)
        try? FileManager.default.removeItem(at: resumeURL(id))
        guard let item = queue[id], item.isPending else { clean(id); pump(); return }
        change { $0.importing(id) }
        pump()
        let recent = library.tracks.filter { $0.addedAt >= item.addedAt && $0.id != id }
        let all = library.tracks
        let places = MusicFileImporter.Places(music: library.store.musicDirectory, artwork: library.store.artworkDirectory)
        let file = stagedURL(id)
        importsRunning += 1
        // when iOS grants no more time the app is suspended; an import that is cut off begins again at the next start
        var time = UIBackgroundTaskIdentifier.invalid
        let endTime = {
            if time != .invalid { UIApplication.shared.endBackgroundTask(time); time = .invalid }
        }
        time = UIApplication.shared.beginBackgroundTask(withName: "Import download") { [weak self] in self?.answerSystem(); endTime() }
        importQueue.async { [self] in
            // on disk before the file is opened, so that `recover` knows what the app was doing if it ends here
            let q = DispatchQueue.main.sync { queue }
            fileQueue.sync { Self.write(q, queueFile) }
            let r = MusicFileImporter.run(item, transferred: file, recent: recent, library: all, places: places, credits: credits, image: cover)
            DispatchQueue.main.async { [self] in
                let done = { [self] in
                    importsRunning -= 1
                    pump()
                    finishSystemEvents()
                    endTime()
                }
                switch r {
                case .success(let t):
                    library.addDownloaded(t) { [self] in
                        change { $0.completed(id, format: t.format, fileSize: t.fileSize) }
                        if let i = queue[id] { changeHistory { $0.add(i) } }
                        clean(id)
                        done()
                    }
                case .failure(let e):
                    ended(id, e.failure)
                    done()
                }
            }
        }
    }

    private func cover(_ u: URL) -> Data? {
        if let d = covers[u] { return d.isEmpty ? nil : d }
        if covers.count > 5 { covers = [:] }
        // a cover that did not come is not waited for again with every song of the album
        let d = MusicFileImporter.fetchImage(u)
        covers[u] = d ?? Data()
        return d
    }

    // MARK: woken by iOS

    /// iOS started or woke the app for finished downloads; `answer` is called when all of them are imported.
    func woken(_ answer: @escaping () -> Void) {
        systemAnswer = answer
        finishSystemEvents()
    }
    private func finishSystemEvents() {
        if ready, systemEventsDone, importsRunning == 0 { answerSystem() }
    }
    private func answerSystem() {
        guard let answer = systemAnswer else { return }
        systemAnswer = nil
        saveNow()
        answer()
    }
}

extension DownloadQueueManager: URLSessionDownloadDelegate {
    // All of these are called on `delegateQueue`.

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = Self.id(downloadTask) else { return }
        // iOS can go on with a stopped transfer only when the server allows it and names the file's version
        let h = downloadTask.response as? HTTPURLResponse
        let ranges = h.map { ($0.statusCode == 206 || $0.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes")
            && ($0.value(forHTTPHeaderField: "ETag") != nil || $0.value(forHTTPHeaderField: "Last-Modified") != nil) }
        // an error page is not progress
        guard h.map({ (200...299).contains($0.statusCode) }) ?? true else { return }
        meter.received(id, totalBytesWritten, total: totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil, resumable: ranges)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = Self.id(downloadTask) else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let resumed = downloadTask.taskDescription?.hasSuffix(":r") == true
            let number = downloadTask.taskIdentifier
            DispatchQueue.main.async { [self] in
                guard ready, tasks[id]?.taskIdentifier == number else { return }
                // the short-lived address behind a paused transfer has run out: begin again at the lasting one
                if resumed, (400...499).contains(code), code != 429 {
                    tasks[id] = nil; meter.end(id); clean(id)
                    change { $0.startOver(id) }
                    pump()
                    return
                }
                switch code {
                case 404, 410: ended(id, .gone)
                case 401, 403, 451: ended(id, .refused)
                default: ended(id, .server(code))
                }
            }
            return
        }
        // the file is gone when this method returns, so it is moved here
        let to = stagedURL(id)
        try? FileManager.default.removeItem(at: to)
        do {
            try FileManager.default.moveItem(at: location, to: to)
            DispatchQueue.main.async { [self] in arrived(id) }
        } catch {
            let f = Self.failure(error)
            DispatchQueue.main.async { [self] in if ready { ended(id, f) } }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = Self.id(task) else { return }
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let resumed = task.taskDescription?.hasSuffix(":r") == true, number = task.taskIdentifier
        let f = Self.failure(error)
        // not even a question went out: it is not the server's fault
        let noService = session.configuration.identifier != nil && !resumed && task.response == nil && task.countOfBytesReceived == 0 && Self.serviceFailed(error)
        DispatchQueue.main.async { [self] in
            guard ready else {
                // the app was closed by the user: iOS stopped the transfer and says where it can go on
                if let data, queue[id]?.isPending == true { try? data.write(to: resumeURL(id), options: .atomic) }
                return
            }
            if noService, tasks[id] === task {
                Diagnostics.shared.log.record(.network, "background downloads unavailable", error: error)
                if self.session === session {
                    session.finishTasksAndInvalidate()
                    let c = URLSessionConfiguration.default
                    c.waitsForConnectivity = true
                    open(c)
                    onlyWhileOpen = true
                }
                tasks[id] = nil; meter.end(id)
                change { $0.startOver(id) }
                pump()
                return
            }
            guard tasks[id]?.taskIdentifier == number else { return }   // paused or removed by the user
            if resumed, data == nil, !f.passing {
                tasks[id] = nil; meter.end(id); clean(id)
                change { $0.startOver(id) }
                pump()
            } else { ended(id, f, resumeData: data) }
        }
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) { if let id = Self.id(task) { meter.waiting(id) } }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [self] in
            systemEventsDone = true
            pump()   // the next songs, before the app is suspended again
            finishSystemEvents()
        }
    }
}

/// Receives iOS's call when downloads finished while the app was not running.
final class SeemlessAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // iOS wants background work to be registered before the app has finished starting
        BGTaskScheduler.shared.register(forTaskWithIdentifier: ReleaseMonitorService.taskId, using: .main) { task in
            guard let t = task as? BGAppRefreshTask, let r = AppModel.shared.releases else { task.setTaskCompleted(success: false); return }
            r.runInBackground(t)
        }
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// A tap on "New album from an artist you follow." opens Following.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let s = response.notification.request.content.userInfo["url"] as? String, let u = URL(string: s) {
            // the window may only just be there
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NotificationCenter.default.post(name: .seemlessDeepLink, object: u) }
        }
        completionHandler()
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        // nothing is on the screen now, so nobody else may have created the app's objects yet
        if identifier == DownloadQueueManager.sessionId, let d = AppModel.shared.downloads { d.woken(completionHandler) } else { completionHandler() }
    }
}
