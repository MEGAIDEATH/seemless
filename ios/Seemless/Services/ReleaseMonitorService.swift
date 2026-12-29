import Foundation
import Combine
import UIKit
import BackgroundTasks
import UserNotifications
import SeemlessCore

/// Watches the artists the user follows for new releases, by itself: when Seemless becomes active, and when iOS
/// gives it a moment in the background. What is new appears in Following; with the user's permission it is also
/// announced and added to their Apple Music library.
/// What is due, what is new and what may happen with it is decided by `ReleaseMonitor` in the core.
final class ReleaseMonitorService: ObservableObject {
    /// Named in Info.plist (BGTaskSchedulerPermittedIdentifiers).
    static let taskId = "io.github.megaideath.seemless.releases"

    @Published private(set) var monitor: ReleaseMonitor
    @Published private(set) var checking = false
    @Published private(set) var problem: String?
    /// iOS does not allow notifications; the switch cannot do anything until the user changes that.
    @Published private(set) var notificationsDenied = false

    /// How the outside world is asked, so that tests can answer.
    struct Sources {
        /// The releases of artists by catalogue identifier. An artist that is missing from the answer could not be asked.
        var releases: ([Int]) async throws -> [Int: [CatalogueItem]]
        var identifier: (String) async throws -> Int?
        var addToAppleMusic: ((Int) async throws -> Void)?
        var notify: (ReleaseMonitor.Notice) async -> Bool
        var active: () async -> Bool
    }
    private let library: LibraryModel
    private let file: URL
    private var sources: Sources!
    private var running: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []

    init(library: LibraryModel, access: AppleMusicAccess? = nil, sources: Sources? = nil) {
        self.library = library
        file = library.store.directory.appendingPathComponent("release-monitor.json")
        monitor = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.seemless.decode(ReleaseMonitor.self, from: $0) } ?? ReleaseMonitor()
        self.sources = sources ?? live(access)
    }

    var isOn: Bool { library.settings.onlineDiscovery && library.settings.monitorReleases && !library.settings.batterySaver }

    // MARK: checking

    /// The app came to the front: whoever is due is looked at. Nothing is asked twice within half a day.
    @MainActor func becameActive() {
        guard isOn, !UITestSeed.isActive || UITestCatalogue.isActive else { return }
        Task { await refreshPermission(); await check() }
    }

    /// Looks at the artists that are due (`all`: at everybody, because the user asked), then does what the user
    /// allowed with what was found. One run at a time.
    @MainActor func check(all: Bool = false, limit: Int = .max) async {
        if let r = running { await r.value; if !all { return } }
        guard isOn else { return }
        let t = Task { @MainActor in await run(all: all, limit: limit) }
        running = t
        await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
        running = nil
    }

    @MainActor private func run(all: Bool, limit: Int) async {
        let followed = library.store.followedArtists
        monitor.keep(only: followed)
        let due = all ? Array(followed.prefix(limit)) : monitor.due(followed, limit: limit)
        if !due.isEmpty {
            checking = true; problem = nil
            defer { checking = false }
            var known: [(FollowedArtist, Int)] = []
            for f in due {
                if Task.isCancelled { return }
                if let id = f.catalogueId ?? monitor.artists[f.key]?.catalogueId { known.append((f, id)); continue }
                do {
                    if let id = try await sources.identifier(f.name) { known.append((f, id)) } else { monitor.failed(f) }
                } catch { if Task.isCancelled { return }; monitor.failed(f); problem = "Some artists could not be checked. They are tried again later." }
            }
            for n in stride(from: 0, to: known.count, by: 10) {
                if Task.isCancelled { break }
                let part = Array(known[n..<min(n + 10, known.count)])
                do {
                    let answers = try await sources.releases(part.map(\.1))
                    for (f, id) in part {
                        // the user may have unfollowed somebody while the answer was on its way
                        guard library.isFollowing(f.name) else { continue }
                        if let l = answers[id] { monitor.record(f, catalogueId: id, releases: l) } else { monitor.failed(f) }
                    }
                } catch {
                    if Task.isCancelled { break }
                    part.forEach { monitor.failed($0.0) }
                    problem = "Apple’s catalogue could not be reached. The artists are checked again later."
                }
                save()
            }
        }
        save()
        await tell()
        await acquire(limit: limit == .max ? 12 : 2)
    }

    // MARK: notices

    @MainActor private func tell() async {
        guard let n = monitor.notice() else { return }
        // someone who has the app open sees the releases in Following
        if !library.settings.notifyReleases { monitor.told(n.ids); save(); return }
        if await sources.active() { monitor.told(n.ids); save(); return }
        if await sources.notify(n) { monitor.told(n.ids); save() }
    }

    /// The user switched notices on: iOS asks them once.
    @MainActor func setNotifications(_ on: Bool) async {
        guard on else { library.settings.notifyReleases = false; return }
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        library.settings.notifyReleases = ok
        notificationsDenied = !ok
    }
    @MainActor func refreshPermission() async {
        guard library.settings.notifyReleases else { return }
        notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    // MARK: getting what is new

    /// Only when the user switched it on, without asking again for each release. A release stays an entry in Following;
    /// it never becomes a song of the library.
    @MainActor private func acquire(limit: Int) async {
        if library.settings.autoAddToAppleMusic, let add = sources.addToAppleMusic {
            for f in monitor.toAdd.prefix(limit) {
                if Task.isCancelled { return }
                guard let id = f.item.albumId else { continue }
                do { try await add(id); monitor.update(f.id) { $0.addedToAppleMusic = true }; save() } catch {
                    Diagnostics.shared.log.record(.network, "release not added to Apple Music", error: error)
                    problem = "New releases could not be added to your Apple Music library: \(error.localizedDescription)"
                    break
                }
            }
        }
    }

    // MARK: in the background

    /// iOS decides when, and may never do it for an app that is rarely opened or was closed by hand.
    func schedule() {
        guard isOn, let at = monitor.nextBackgroundRun(library.store.followedArtists) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskId); return
        }
        let r = BGAppRefreshTaskRequest(identifier: Self.taskId)
        r.earliestBeginDate = at
        do { try BGTaskScheduler.shared.submit(r) } catch { Diagnostics.shared.log.record(.background, "release check could not be scheduled", error: error) }
    }

    func runInBackground(_ task: BGAppRefreshTask) {
        // about 30 seconds: a few artists at a time, the longest waiting first; the rest next time
        let work = Task { @MainActor in
            await self.check(limit: 20)
            self.schedule()
            self.library.saveNow()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }

    private func save() { do { try JSONEncoder.seemless.encode(monitor).write(to: file, options: .atomic) } catch { Diagnostics.shared.log.record(.background, "release list could not be saved", error: error) } }

    // MARK: the real sources

    private func live(_ access: AppleMusicAccess?) -> Sources {
        let test = UITestCatalogue.isActive
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/New", isDirectory: true)
        let client = ITunesDiscoveryClient(http: test ? UITestCatalogue.http : URLSessionFetcher(), cache: test ? nil : ResponseCache(directory: dir), country: Locale.current.region?.identifier ?? "US")
        return Sources(
            releases: { [weak access] ids in
                var out: [Int: [CatalogueItem]] = [:]
                if let api = access?.api {
                    for id in ids {
                        try Task.checkCancellation()
                        do { out[id] = try await api.recentReleases(artistId: id) } catch OnlineError.notFound { continue } catch { await access?.noticed(error); break }
                    }
                }
                let rest = ids.filter { out[$0] == nil }
                guard !rest.isEmpty else { return out }
                let l = try await client.albums(artistIds: rest, perArtist: 25, maxAge: 3_600)
                rest.forEach { id in out[id] = l.filter { $0.artistId == id } }
                return out
            },
            identifier: { try await client.artistId($0) },
            addToAppleMusic: access.map { a in { id in guard a.ready else { throw AppleMusicAccess.Refusal(errorDescription: "Seemless is not connected to Apple Music.") }; try await a.addToLibrary(albumId: id) } },
            notify: { n in
                let c = UNUserNotificationCenter.current(), s = await c.notificationSettings()
                guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return false }
                let content = UNMutableNotificationContent()
                content.title = n.title; content.body = n.body; content.sound = .default
                content.threadIdentifier = "releases"; content.userInfo = ["url": "seemless://following"]
                return (try? await c.add(UNNotificationRequest(identifier: "releases." + (n.ids.first ?? "0"), content: content, trigger: nil))) != nil
            },
            active: { await MainActor.run { UIApplication.shared.applicationState == .active } })
    }
}
