import Foundation
import UIKit
import Combine
import WidgetKit
import SeemlessCore
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Builds what widgets show from the library (pure: no files, no WidgetKit; tested).
enum WidgetSnapshotBuilder {
    struct Input {
        var now: Date
        var calendar: Calendar
        var current: Track?
        var isPlaying: Bool
        var positionMs: Int64
        var durationMs: Int64
        var looping: Bool
        var loopLabel: String?
        var tracks: [Track]
        var recentlyPlayed: [Track]
        var playlists: [Playlist]
        var loops: [SavedLoop]
        var history: [ListenRecord]
        var recognitions: [RecognitionRecord]
        var feed: DiscoveryFeed
        var loopFeaturesEnabled: Bool
        /// File name of a song's artwork thumbnail (nil = no artwork).
        var artworkName: (Track) -> String?
    }

    static func build(_ i: Input) -> WidgetSnapshot {
        var s = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: i.now.timeIntervalSince1970.rounded(.down)))
        var byId: [UUID: Track] = [:]
        for t in i.tracks { byId[t.id] = t }
        func item(_ t: Track, detail: String? = nil) -> WidgetItem {
            WidgetItem(id: t.id.uuidString, title: t.title, subtitle: t.displayArtist, detail: detail, url: "seemless://track/\(t.id.uuidString)", artwork: i.artworkName(t))
        }
        if let t = i.current {
            s.nowPlaying = WidgetNowPlaying(trackId: t.id.uuidString, title: t.title, artist: t.displayArtist, album: t.album, isPlaying: i.isPlaying,
                                            positionMs: max(0, i.positionMs), durationMs: max(i.durationMs, t.durationMs), capturedAt: s.generatedAt,
                                            looping: i.looping, loopLabel: i.loopLabel, artwork: i.artworkName(t), favorite: t.favorite)
        }
        s.recentlyPlayed = i.recentlyPlayed.prefix(8).map { item($0) }
        let favourites = i.tracks.filter { $0.favorite }.sorted { a, b in
            let x = a.favoritedAt ?? .distantPast, y = b.favoritedAt ?? .distantPast
            return x != y ? x > y : a.title < b.title
        }
        s.favoriteSongs = favourites.prefix(8).map { item($0) }
        let favPlaylists = i.playlists.filter { $0.favorite }.sorted { a, b in
            let x = a.favoritedAt ?? .distantPast, y = b.favoritedAt ?? .distantPast
            return x != y ? x > y : a.name < b.name
        }
        s.favoritePlaylists = favPlaylists.prefix(8).map { (p: Playlist) -> WidgetItem in
                let first = p.trackIds.lazy.compactMap { byId[$0] }.first
                return WidgetItem(id: p.id.uuidString, title: p.name, subtitle: nil, detail: p.trackIds.count == 1 ? "1 song" : "\(p.trackIds.count) songs",
                                  url: "seemless://playlist/\(p.id.uuidString)", artwork: p.artworkId.map { "\($0.uuidString)-0.jpg" } ?? first.flatMap(i.artworkName))
            }
        if let m = i.feed.mixes.first(where: { $0.kind == .daily }) ?? i.feed.mixes.first {
            s.smartMix = WidgetItem(id: m.id, title: m.title, subtitle: m.subtitle, detail: "\(m.trackIds.count) songs",
                                    url: "seemless://mix/\(m.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? m.id)",
                                    artwork: m.trackIds.lazy.compactMap { byId[$0] }.first.flatMap(i.artworkName))
        }

        // Listening and loops over the last seven days (today included), in the user's calendar.
        let today = i.calendar.startOfDay(for: i.now)
        let weekStart = i.calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let todayMs = Int64(today.timeIntervalSince1970 * 1000), weekMs = Int64(weekStart.timeIntervalSince1970 * 1000)
        var perDay = [Int64](repeating: 0, count: 7)
        var artistMs: [String: Int64] = [:], songCount: [String: (Int, ListenRecord)] = [:]
        var minutesToday: Int64 = 0, loopPasses = 0, loopMs: Int64 = 0
        for r in i.history where r.startedAt >= weekMs {
            let day = i.calendar.dateComponents([.day], from: weekStart, to: Date(timeIntervalSince1970: Double(r.startedAt) / 1000)).day ?? 0
            if (0..<7).contains(day) { perDay[day] += r.listenedMs }
            if r.startedAt >= todayMs { minutesToday += r.listenedMs }
            if r.loopPass > 0 { loopPasses += 1; loopMs += r.listenedMs }
            if let a = r.artist ?? r.albumArtist, !a.isEmpty { artistMs[a, default: 0] += r.listenedMs }
            if r.meaningful { let e = songCount[r.trackKey]; songCount[r.trackKey] = ((e?.0 ?? 0) + 1, e?.1 ?? r) }
        }
        s.listening.minutesToday = Int(minutesToday / 60_000)
        s.listening.minutesThisWeek = Int(perDay.reduce(0, +) / 60_000)
        s.listening.lastSevenDays = perDay.map { Int($0 / 60_000) }
        s.listening.topArtistThisWeek = artistMs.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
        if let top = songCount.max(by: { $0.value.0 != $1.value.0 ? $0.value.0 < $1.value.0 : $0.key > $1.key })?.value {
            let r = top.1
            if let id = r.localTrackId, let t = byId[id] { s.listening.topSongThisWeek = item(t, detail: "\(top.0) plays") }
            else { s.listening.topSongThisWeek = WidgetItem(id: r.trackKey, title: r.title, subtitle: r.artist, detail: "\(top.0) plays", url: "seemless://recap", artwork: nil) }
        }

        s.loopFeaturesEnabled = i.loopFeaturesEnabled
        s.loopStats.savedLoops = i.loops.count
        s.loopStats.songsWithLoops = Set(i.loops.map(\.trackId)).count
        s.loopStats.passesThisWeek = loopPasses
        s.loopStats.minutesLoopedThisWeek = Int(loopMs / 60_000)
        if let top = i.loops.filter({ $0.passCount > 0 }).max(by: { $0.passCount != $1.passCount ? $0.passCount < $1.passCount : $0.id.uuidString > $1.id.uuidString }),
           let t = byId[top.trackId] {
            s.loopStats.topLoop = item(t, detail: "\(top.passCount) passes")
        }

        if let r = i.recognitions.first {
            let linked = r.linkedTrackId.flatMap { byId[$0] }
            s.discovery.lastRecognized = WidgetItem(id: r.id.uuidString, title: r.media.title, subtitle: r.media.artist, detail: nil,
                                                    url: linked.map { "seemless://track/\($0.id.uuidString)" } ?? "seemless://identify",
                                                    artwork: linked.flatMap(i.artworkName))
        }
        s.discovery.recognitionsThisWeek = i.recognitions.filter { $0.recognizedAt >= weekStart }.count
        s.discovery.newArtists = Array(i.feed.discoveredArtists.prefix(3))
        return s
    }

    /// Which widget kinds show something that changed (so only those are reloaded; reloads are budgeted by iOS).
    static func changedKinds(_ a: WidgetSnapshot?, _ b: WidgetSnapshot) -> Set<String> {
        guard let a else { return Set(allKinds) }
        var k = Set<String>()
        func np(_ s: WidgetSnapshot) -> WidgetNowPlaying? {
            // position alone changing does not need a reload: widgets draw progress with a timer
            guard var n = s.nowPlaying else { return nil }
            if n.isPlaying { n.positionMs = 0; n.capturedAt = .distantPast }
            return n
        }
        let npChanged = np(a) != np(b)
            || (a.nowPlaying?.isPlaying == true && b.nowPlaying?.isPlaying == true
                && abs(projected(a.nowPlaying!, at: b.generatedAt) - Double(b.nowPlaying!.positionMs)) > 3_000)
        if npChanged { k.insert(WidgetKinds.nowPlaying); k.insert(WidgetKinds.loop) }
        if a.recentlyPlayed != b.recentlyPlayed { k.insert(WidgetKinds.recentlyPlayed) }
        if a.favoritePlaylists != b.favoritePlaylists { k.insert(WidgetKinds.favoritePlaylists) }
        if a.favoriteSongs != b.favoriteSongs { k.insert(WidgetKinds.favoriteSongs) }
        if a.smartMix != b.smartMix { k.insert(WidgetKinds.smartMix) }
        if a.loopStats != b.loopStats || a.loopFeaturesEnabled != b.loopFeaturesEnabled { k.insert(WidgetKinds.loopStats); k.insert(WidgetKinds.loop) }
        if a.discovery != b.discovery { k.insert(WidgetKinds.discovery) }
        if a.listening != b.listening { k.insert(WidgetKinds.listening) }
        return k
    }

    private static func projected(_ n: WidgetNowPlaying, at d: Date) -> Double { Double(n.positionMs) + d.timeIntervalSince(n.capturedAt) * 1000 }

    static let allKinds = [WidgetKinds.nowPlaying, WidgetKinds.recentlyPlayed, WidgetKinds.favoritePlaylists, WidgetKinds.favoriteSongs, WidgetKinds.smartMix,
                           WidgetKinds.loop, WidgetKinds.loopStats, WidgetKinds.discovery, WidgetKinds.listening, WidgetKinds.identify]
}

/// Keeps widgets, the optional Live Activity and the App Intents connected to the app. Writes the
/// shared snapshot (debounced) when something widgets show changes, and asks WidgetKit to reload only
/// the affected kinds. iOS decides when reloads actually happen; nothing here refreshes continuously.
final class WidgetBridge {
    private let library: LibraryModel
    private let player: PlayerController
    private let mixes: MixService
    private var bag: Set<AnyCancellable> = []
    /// What the widgets were given last (used on `io` only, after init).
    private var last: WidgetSnapshot?
    private let container = WidgetStore.container
    private let covers: WidgetCoverBridge
    private let io = DispatchQueue(label: "Seemless widgets", qos: .utility)
    private var liveActivityTrack: String?

    init(library: LibraryModel, player: PlayerController, mixes: MixService) {
        self.library = library; self.player = player; self.mixes = mixes
        covers = WidgetCoverBridge(library: library)
        last = WidgetStore.load(from: container)
        // a new version can draw the same data differently: every widget is drawn again once
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = version + "#" + (AppGroup.resolve()?.id ?? "")
        if UserDefaults.standard.string(forKey: "widgetsDrawnBy") != build {
            UserDefaults.standard.set(build, forKey: "widgetsDrawnBy")
            last = nil
            WidgetCenter.shared.reloadAllTimelines()
        }
        SeemlessIntentBridge.handler = { [weak self] c in self?.handle(c) ?? false }
        if let asked = BatterySaverShare.takeAsked() { setBatterySaver(asked) }
        library.$settings.map(\.batterySaver).removeDuplicates().sink { on in
            guard BatterySaverShare.isOn() != on else { return }
            BatterySaverShare.set(on)
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadControls(ofKind: BatterySaverShare.controlKind) }
        }.store(in: &bag)
        let trigger = PassthroughSubject<Void, Never>()
        player.$current.map { _ in () }.merge(with: player.$isPlaying.map { _ in () }, player.$resolved.map { _ in () }).sink { trigger.send() }.store(in: &bag)
        library.$tracks.map { _ in () }.merge(with: library.$playlists.map { _ in () }, library.$loops.map { _ in () }, library.$historyVersion.map { _ in () },
                                              library.$settings.map { _ in () }, mixes.$feed.map { _ in () }).sink { trigger.send() }.store(in: &bag)
        trigger.debounce(for: .seconds(1), scheduler: DispatchQueue.main).sink { [weak self] in self?.update() }.store(in: &bag)
    }

    var available: Bool { container != nil }

    /// Main thread: takes the library as it is. Building the snapshot (it reads the listening history)
    /// and writing it happen on a background queue, artwork first, so a reloaded widget never references
    /// a thumbnail that is not there yet. `done` is called on the main thread.
    func update(done: @escaping () -> Void = {}) {
        let state = input()
        let artwork = library.artworkStore
        io.async { [weak self] in
            defer { DispatchQueue.main.async(execute: done) }
            guard let self else { return }
            var snap = WidgetSnapshotBuilder.build(state)
            if let t = state.current, t.hasArtwork { snap.nowPlaying?.tint = artwork.accent(t.id).map(Self.darkHex) }
            let playing = snap.nowPlaying
            DispatchQueue.main.async { [weak self] in self?.updateLiveActivity(playing) }
            guard let dir = self.container else { return }
            let kinds = WidgetSnapshotBuilder.changedKinds(self.last, snap)
            guard !kinds.isEmpty else { return }
            self.last = snap
            Self.writeArtwork(for: snap, in: dir, store: artwork)
            guard WidgetStore.save(snap, to: dir) else {
                Diagnostics.shared.log.record(.background, "widget data could not be written")
                self.last = nil
                return
            }
            for k in kinds { WidgetCenter.shared.reloadTimelines(ofKind: k) }
        }
    }

    private func input() -> WidgetSnapshotBuilder.Input {
        let store = library.artworkStore
        let label: String? = player.resolved.map { r in
            switch r.source {
            case .saved(let id): return library.loops.first { $0.id == id }?.name ?? "Saved loop"
            case .detected(let rank): return rank == 0 ? "Best detected loop" : "Detected loop \(rank + 1)"
            }
        }
        return .init(now: Date(), calendar: .current, current: player.current, isPlaying: player.isPlaying, positionMs: player.positionMs,
                     durationMs: player.durationMs, looping: player.isLooping, loopLabel: player.isLooping ? label : nil,
                     tracks: library.tracks, recentlyPlayed: library.recentlyPlayed, playlists: library.playlists, loops: library.loops,
                     history: library.history.records, recognitions: library.store.recognitions, feed: mixes.feed,
                     loopFeaturesEnabled: library.settings.loopFeaturesEnabled,
                     artworkName: { t in t.hasArtwork ? "\(t.id.uuidString)-\(store.revision(t.id)).jpg" : nil })
    }

    /// Small JPEG thumbnails of the artwork widgets reference; files no longer referenced are removed.
    static func writeArtwork(for s: WidgetSnapshot, in dir: URL, store: ArtworkStore) {
        var names: [String: String] = [:]   // file → track id
        func add(_ name: String?, _ id: String) { if let name { names[name] = id } }
        if let n = s.nowPlaying { add(n.artwork, n.trackId) }
        for i in s.recentlyPlayed + s.favoriteSongs { add(i.artwork, i.id) }
        for i in [s.loopStats.topLoop, s.listening.topSongThisWeek, s.discovery.lastRecognized].compactMap({ $0 }) where UUID(uuidString: i.id) != nil { add(i.artwork, i.id) }
        // playlists reference their own picture or, like mixes, their first song's artwork: the file name carries its id
        for i in s.favoritePlaylists + [s.smartMix].compactMap({ $0 }) { if let a = i.artwork { add(a, String(a.prefix(36))) } }
        let fm = FileManager.default
        for (name, idString) in names {
            let url = dir.appendingPathComponent(name)
            guard !fm.fileExists(atPath: url.path), let id = UUID(uuidString: String(idString.prefix(36))) else { continue }
            if let img = ArtworkStore.decode(store.url(id), maxPixel: 300), let data = img.jpegData(compressionQuality: 0.8) {
                _ = WidgetStore.write(data, to: url)
            }
        }
        let keep = Set(names.keys).union([WidgetStore.fileName, WidgetStore.readMarker, WidgetCovers.folderName])
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(f) {
            try? fm.removeItem(at: dir.appendingPathComponent(f))
        }
    }

    private func setBatterySaver(_ on: Bool) {
        guard library.settings.batterySaver != on else { return }
        library.settings.batterySaver = on
        player.applySoundSettings()
        // the app may be asleep again in a moment
        library.savePending()
    }

    private func handle(_ c: SeemlessCommand) -> Bool {
        switch c {
        case .play where player.isPlaying: break
        case .pause: if player.isPlaying { player.pause() }
        case .playPause, .play:
            if player.current == nil, let t = library.recentlyPlayed.first { player.play([t], startAt: 0, shuffle: false) } else { player.togglePlayPause() }
        case .next: player.next()
        case .previous: player.previous()
        case .toggleLoop:
            guard library.settings.loopFeaturesEnabled else { return false }
            player.setLoopPlayback(!library.settings.loopPlayback)
        case .playFavorites:
            let ts = library.tracks.filter(\.favorite)
            guard !ts.isEmpty else { return false }
            player.play(ts, startAt: 0, shuffle: nil)
        case .playMix(let id):
            guard let m = mixes.feed.mixes.first(where: { $0.id == id }) ?? mixes.feed.mixes.first else { return false }
            let ts = m.trackIds.compactMap { library.track($0) }
            guard !ts.isEmpty else { return false }
            player.play(ts, startAt: 0, shuffle: false)
        case .batterySaver(let on): setBatterySaver(on)
        case .openIdentify:
            NotificationCenter.default.post(name: .seemlessDeepLink, object: URL(string: "seemless://identify")!)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.update() }
        return true
    }

    /// The artwork's colour, dark enough for white text.
    static func darkHex(_ c: UIColor) -> String {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        UIColor(hue: h, saturation: min(s, 0.8), brightness: min(b, 0.42), alpha: 1).getRed(&r, green: &g, blue: &bl, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(r), byte(g), byte(bl))
    }

    // MARK: Live Activity

    private func updateLiveActivity(_ np: WidgetNowPlaying?) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        let enabled = library.settings.liveActivity && !library.settings.batterySaver && ActivityAuthorizationInfo().areActivitiesEnabled
        let activities = Activity<NowPlayingAttributes>.activities
        guard enabled, let np else {
            for a in activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
            liveActivityTrack = nil
            return
        }
        let state = NowPlayingAttributes.ContentState(
            title: np.title, artist: np.artist, isPlaying: np.isPlaying,
            startedAt: np.isPlaying ? np.capturedAt.addingTimeInterval(-Double(np.positionMs) / 1000) : nil,
            positionMs: np.positionMs, durationMs: np.durationMs, looping: np.looping, loopLabel: np.loopLabel)
        let content = ActivityContent(state: state, staleDate: nil)
        if let a = activities.first(where: { $0.attributes.trackId == np.trackId }) {
            Task { await a.update(content) }
        } else {
            for a in activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
            _ = try? Activity.request(attributes: NowPlayingAttributes(trackId: np.trackId), content: content, pushType: nil)
        }
        liveActivityTrack = np.trackId
        #endif
    }
}
