import Foundation
import Combine
import SeemlessCore

/// Animated Artwork: saves the moving covers of the library's albums and the moving pictures of its and the followed
/// artists on the iPhone, so that they play without a connection. Not every album or artist has one. Where the clips come from
/// is in `MotionArtwork`, what is asked for and when in `MotionIndex`.
final class MotionArtworkService: ObservableObject {
    struct Progress: Equatable { var done = 0; var total: Int; var found = 0 }
    @Published private(set) var progress: Progress?
    @Published private(set) var result: String?
    @Published private(set) var index: MotionIndex
    /// Saved clips are shown, and new albums and artists are looked up by themselves.
    @Published var isOn: Bool { didSet { UserDefaults.standard.set(isOn, forKey: "motion.on"); if isOn { lookByItself() } else { stop() } } }
    @Published var wifiOnly: Bool { didSet { UserDefaults.standard.set(wifiOnly, forKey: "motion.wifi") } }
    /// How much room the clips may take, in MB; 0 is no limit.
    @Published var room: Int { didSet { UserDefaults.standard.set(room, forKey: "motion.room"); if room == 0 || room > oldValue { notBefore = .distantPast } } }
    static let rooms = [250, 500, 1_000, 2_000, 0]

    private unowned let library: LibraryModel
    private let catalogue: AppleMusicCatalogService
    private let source: MotionArtwork
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("index.json") }
    private var work: Task<Void, Never>?
    private var notBefore = Date.distantPast
    private var bag: Set<AnyCancellable> = []

    init(library: LibraryModel, catalogue: AppleMusicCatalogService? = nil, http: HTTPFetching? = nil, interval: TimeInterval = 2) {
        self.library = library; self.catalogue = catalogue ?? Catalogue.shared
        source = MotionArtwork(http: http ?? (UITestCatalogue.isActive ? UITestCatalogue.http : MotionFetcher()), country: Locale.current.region?.identifier ?? "US", interval: interval)
        folder = library.store.directory.appendingPathComponent("Motion", isDirectory: true)
        let d = UserDefaults.standard
        isOn = d.bool(forKey: "motion.on"); wifiOnly = d.object(forKey: "motion.wifi") as? Bool ?? true; room = d.object(forKey: "motion.room") as? Int ?? 1_000
        var i = (try? Data(contentsOf: folder.appendingPathComponent("index.json"))).flatMap { try? JSONDecoder().decode(MotionIndex.self, from: $0) } ?? MotionIndex()
        // a clip whose file is gone (a restored backup has none) is asked for again
        let there = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        i.answers = i.answers.filter { $0.value.bytes == nil || there.contains($0.key + ".mp4") }
        index = i
        library.contentChanged.debounce(for: .seconds(30), scheduler: DispatchQueue.main).sink { [weak self] in self?.lookByItself() }.store(in: &bag)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.lookByItself() }
    }

    // MARK: Showing

    func clip(album: AlbumID?) -> URL? { isOn ? album.flatMap { index.clip(album: $0.raw) }.map(url) : nil }
    func clip(artist key: String, number: Int? = nil) -> URL? { isOn ? index.clip(artist: key, number: number).map(url) : nil }
    /// The clip of a song's album, unless the user gave the song a picture of their own.
    func clip(of t: Track) -> URL? { t.artworkEdited ? nil : saved(t) }
    /// The user's own for the song or its album, else Apple's: with the shape it has.
    func cover(of t: Track) -> (clip: URL?, picture: URL?, aspect: CGFloat?) {
        let own = OwnArtwork.shared, album = library.index.albumOfTrack[t.id].map { OwnArtwork.Subject.album($0) }
        for s in [.song(t.id), album].compactMap({ $0 }) where own.has(s) { return (own.clip(s), own.picture(s), own.aspect(s)) }
        return (clip(of: t), nil, nil)
    }
    private func saved(_ t: Track) -> URL? { clip(album: library.index.albumOfTrack[t.id])
    }
    private func url(_ name: String) -> URL { folder.appendingPathComponent(name + ".mp4") }

    // MARK: Saving

    private func lookByItself() {
        guard isOn, work == nil, Date() >= notBefore, library.settings.onlineDiscovery, ResourceGovernor.shared.policy.allowsDeferrable else { return }
        look(quiet: true)
    }

    /// The user asked for it: from then on it goes on by itself.
    func start() {
        notBefore = .distantPast
        if !isOn { isOn = true }
        // turning it on may have started it already
        if work == nil { look(quiet: false) }
    }
    func stop() { work?.cancel(); work = nil; progress = nil }

    func deleteAll() {
        stop(); isOn = false; index.forgetClips(); result = nil
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "mp4" { try? FileManager.default.removeItem(at: f) }
        save()
    }

    private func look(quiet: Bool) {
        guard !BatterySaver.isOn else { if !quiet { result = "Battery Saver is on, so nothing is downloaded." }; return }
        let i = library.index, followed = library.store.followedArtists, have = index
        work = Task { @MainActor [weak self] in
            let open = await Task.detached(priority: .utility) { MotionIndex.wishes(i, followed: followed).filter { have.isDue($0) } }.value
            await self?.go(open, quiet: quiet)
            if !Task.isCancelled { self?.work = nil; self?.progress = nil }
        }
    }

    @MainActor private func go(_ open: [MotionIndex.Wish], quiet: Bool) async {
        guard !Task.isCancelled else { return }
        guard !open.isEmpty else { if !quiet { result = "Every album and artist has been looked at. New ones follow by themselves." }; return }
        result = nil; progress = Progress(total: open.count)
        do {
            var folder = folder, v = URLResourceValues()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // they can be downloaded again, so they do not belong in a backup
            v.isExcludedFromBackup = true; try? folder.setResourceValues(v)
        } catch { result = "The clips cannot be saved. \(error.localizedDescription)"; return }
        var failures = 0, problem = "", full = false
        for w in open {
            await ResourceGovernor.shared.untilCool()
            if Task.isCancelled { return }
            if room > 0, index.bytes >= room << 20 { full = true; break }
            do { try await one(w); failures = 0 } catch {
                if Task.isCancelled { return }
                failures += 1
                problem = (error as? URLError)?.networkUnavailableReason == .expensive ? "It goes on when the iPhone is on Wi-Fi." : error.localizedDescription
                if failures >= 3 { break }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            if Task.isCancelled { return }
            progress?.done += 1
        }
        save()
        let n = progress?.found ?? 0
        let done = n == 0 ? "No new animated artwork was found." : "\(n) animated artwork\(n == 1 ? " was" : "s were") saved."
        if failures >= 3 { notBefore = Date().addingTimeInterval(1_800); result = "\(done) Stopped before the end: \(problem)" }
        else if full { notBefore = .distantFuture; result = "\(done) The space you allow is used up." }
        else { result = done }
    }

    @MainActor private func one(_ w: MotionIndex.Wish) async throws {
        var s = index.subject(w)
        if s == nil {
            let number: Int?
            switch w.kind {
            case .album(let title, let artist): number = try await catalogue.albums.find(title: title, artist: artist)?.albumId
            case .artist(let name): number = try await catalogue.artists.identifier(name)
            }
            if Task.isCancelled { return }
            index.learn(w, number: number); save()
            s = index.subject(w)
        } else if let n = w.number { index.learn(w, number: n) }
        guard let s, index.answers[s.name]?.bytes == nil else { return }
        let source = source, url = url(s.name)
        // on this iPhone an artist's picture fills the width, a cover too
        var size: Int?
        do {
            size = try await Task.detached(priority: .utility) { () -> Int? in
                guard let a = try await source.address(s), let d = try await source.clip(a, pixels: 900) else { return nil }
                try d.write(to: url, options: .atomic)
                return d.count
            }.value
        } catch { guard MotionIndex.isFinal(error) else { throw error } }
        if Task.isCancelled { try? FileManager.default.removeItem(at: url); return }
        // written down at once, found or not: when iOS ends Seemless in the middle, nothing is searched twice
        index.answers[s.name] = .init(at: Date(), bytes: size); save()
        if size != nil { progress?.found += 1 }
    }

    private func save() { if let d = try? JSONEncoder().encode(index) { try? d.write(to: file, options: .atomic) } }
}

/// Clips are large: over Wi-Fi only, unless the user allows mobile data.
struct MotionFetcher: HTTPFetching {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        if BatterySaver.isOn { throw BatterySaver.Offline() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.allowsExpensiveNetworkAccess = UserDefaults.standard.object(forKey: "motion.wifi") as? Bool == false
        let (d, r) = try await URLSession.shared.data(for: req)
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
