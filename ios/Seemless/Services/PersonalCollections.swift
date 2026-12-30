import Foundation
import Combine
import UIKit
import SeemlessCore

/// What Seemless makes from the user's own listening: Rotation, the monthly and yearly Replays, and
/// Milestones. Worked out off the main thread after the history or the library changed (every two
/// minutes at most, and never while nobody can see the app), and kept until then, so opening a page never recomputes anything.
final class PersonalCollections: ObservableObject {
    /// A mix as it is shown, whatever made it.
    struct MixItem: Identifiable, Equatable {
        let id: String, title: String, bold: String, light: String, about: String
        /// The songs that play.
        var trackIds: [UUID]
        /// All, with those that are not in the library.
        var count: Int
        var isRotation: Bool { id.hasPrefix(SeemlessMix.rotation) }
    }
    /// The mixes on show, in order, and those put away because nobody opened them.
    @Published private(set) var shelf: [MixItem] = []
    @Published private(set) var resting: [MixItem] = []
    /// The Rotations beside the first one, with their missing songs.
    @Published private(set) var moreRotations: [String: [Rotation.Entry]] = [:]
    private weak var mixes: MixService?
    private var items: [String: MixItem] = [:]
    /// The songs of Rotation that play.
    @Published private(set) var rotation: [Track] = []
    /// Those and, between them, the songs that are not in the library.
    @Published private(set) var rotationEntries: [Rotation.Entry] = []
    /// Every song that was missing in Rotation, the newest first; those that have been added since are marked.
    @Published private(set) var wanted: [WantedSong] = []
    /// Similar artists and songs are being looked up.
    @Published private(set) var searching = false
    @Published private(set) var rotationUpdatedAt: Date?
    /// The genre Rotation keeps to, whether the user chose it, and why it is short (if it is).
    @Published private(set) var rotationGenre: Genre?
    @Published private(set) var rotationNote: String?
    /// The genres of the library it can keep to.
    @Published private(set) var rotationGenres: [Genre] = []
    @Published private(set) var replays: [Replay] = []
    @Published private(set) var milestones: [MilestoneState] = []
    /// Reached by the latest listens, waiting to be shown.
    @Published var celebrating: [MilestoneState] = []
    private unowned let library: LibraryModel
    private weak var artistInfo: ArtistInfoService?
    private let finder: RotationFinder
    private var owned = OwnedSongs([])
    /// Made with `owned`; before that when it is first needed. Going through all songs again for every look is too slow.
    private lazy var resolver = PrimaryArtist(tracks: library.tracks)
    private var bag: Set<AnyCancellable> = []
    /// Songs whose file was there at the last look: hundreds are asked for at once, and asking for each file costs time.
    private var here: Set<UUID> = []
    private func isHere(_ t: Track) -> Bool { here.contains(t.id) || library.isAvailable(t) }
    private var generation = 0, milestoneCheck = false, checkAgain = false, milestonesWaiting = false

    init(library: LibraryModel, artistInfo: ArtistInfoService? = nil, pages: ArtistPageService? = nil, mixes: MixService? = nil) {
        self.mixes = mixes
        self.library = library; self.artistInfo = artistInfo; finder = RotationFinder(library: library, pages: pages)
        library.contentChanged.merge(with: library.$historyVersion.dropFirst().map { _ in () }).debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.paced.ask() }.store(in: &bag)
        library.$settings.map(\.onlineDiscovery).removeDuplicates().dropFirst().debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] on in if on { self?.refresh() } }.store(in: &bag)
        mixes?.$feed.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showMixes() }.store(in: &bag)
        // a new day: other songs, and a mix nobody opened may go
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
            guard let self else { return }
            if self.milestonesWaiting { self.milestonesWaiting = false; self.checkMilestones() }
            if self.library.store.mixShelf.madeOn != LocalDate.today().epochDay { self.paced.ask() } else { self.showMixes() }
        }.store(in: &bag)
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// What follows changes by itself. An empty library that gets its first songs does not wait long.
    private lazy var paced = PacedWork(interval: { [weak self] in self?.shelf.isEmpty == false ? 120 : 5 }) { [weak self] done in
        guard let self else { return done() }
        self.compute(force: false, remake: false, done)
    }
    private static let queue = DispatchQueue(label: "Seemless personal collections", qos: .utility)

    /// `remake`: also the other mixes, which otherwise change once a day.
    func refresh(updateRotation force: Bool = false, remake: Bool = false) {
        paced.noteDone()
        compute(force: force, remake: remake) {}
    }

    private func compute(force: Bool, remake: Bool, _ done: @escaping () -> Void) {
        generation += 1
        let gen = generation
        let tracks = library.tracks, records = library.history.records, stored = library.store.replays, earned = library.store.milestones
        let state = library.store.rotation, preferences = library.store.mixPreferences
        let shelf = library.store.mixShelf
        let loops = library.loops, found = finder.found
        let analysed = Dictionary(tracks.compactMap { t in (library.analysis(for: t.id)?.result.tempoBpm).map { (t.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let artistGenres = artistInfo?.artistGenres ?? [:]
        let locate = library.locator()
        Self.queue.async { [weak self] in
            let today = LocalDate.today()
            let replays = Replays.all(records, today: today, stored: stored)
            let milestones = Milestones.evaluate(Self.inputs(tracks, records, loops), stored: earned)
            var next: RotationState?
            var tempo = analysed
            for t in tracks { if let b = t.mixAnalysis?.bpm, b > 0 { tempo[t.id] = b } }
            var input = Rotation.Input(tracks: tracks, history: records, preferences: preferences, available: [], artistGenres: artistGenres,
                                       similar: found.similarKeys, tempo: tempo, catalogue: found.candidates)
            let fm = FileManager.default
            input.available = Set(tracks.filter { fm.fileExists(atPath: locate($0).path) }.map(\.id))
            if force || Rotation.isDue(state, listens: records.reduce(0) { $0 + ($1.genuine ? 1 : 0) }, now: Date()) { next = Rotation.update(state, input) }
            let directions = Rotation.directions(tracks: tracks, artistGenres: artistGenres), owned = OwnedSongs(tracks), resolver = PrimaryArtist(tracks: tracks)
            let more = Rotation.more(next ?? state, shelf.rotations, input, force: force, directions: directions)
            var made: [String: [UUID]]?
            if shelf.madeOn != today.epochDay || remake || shelf.songs.isEmpty {
                made = SeemlessMix.make(.init(tracks: tracks, history: records, preferences: preferences, available: input.available, artistGenres: artistGenres, tempo: tempo))
            }
            DispatchQueue.main.async {
                defer { done() }
                guard let self, self.generation == gen else { return }
                let genres = directions.map(\.genre)
                if genres != self.rotationGenres { self.rotationGenres = genres }
                self.owned = owned; self.resolver = resolver; self.here = input.available
                let finished = Replays.finished(replays)
                var save = false
                if finished != self.library.store.replays { self.library.store.replays = finished; save = true }
                if let next, next != self.library.store.rotation { self.library.store.rotation = next; save = true }
                if more != shelf.rotations || made != nil {
                    self.library.store.mixShelf.rotations = more
                    if let made { self.library.store.mixShelf.songs = made; self.library.store.mixShelf.madeOn = today.epochDay }
                    self.library.store.rotation.wanted = Rotation.track(self.library.store.rotation.wanted, adding: more.values.flatMap(\.missing).sorted { $0.id < $1.id }, owned: owned, day: today.epochDay)
                    save = true
                }
                if save { self.library.scheduleSave() }
                if replays != self.replays { self.replays = replays }
                if milestones != self.milestones { self.milestones = milestones }
                self.showRotation()
                self.lookFurther(input)
            }
        }
    }

    /// Once a day: similar artists, their songs and the tempo of all of them. Rotation is made again with what was found.
    private func lookFurther(_ input: Rotation.Input) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let all = [self.library.store.rotation] + self.library.store.mixShelf.rotations.sorted { $0.key < $1.key }.filter { $0.key.hasPrefix(SeemlessMix.genreRotation) && !($0.value.trackIds.isEmpty && $0.value.missing.isEmpty) }.map(\.value)
            guard let state = all.first(where: { self.finder.isDue($0) }) else { return }
            let main = state.direction == all[0].direction
            self.searching = true
            // songs that are heard now set the tempo to look for; then those that are in Rotation
            let recent = input.history.suffix(60).reversed().compactMap(\.localTrackId)
            var seen = Set<UUID>()
            self.finder.measureOwn(Array((recent + state.trackIds).filter { seen.insert($0).inserted && input.tempo[$0] == nil }.prefix(16)))
            let better = await self.finder.gather(input, state: state, previews: main ? 40 : 20) { [weak self] in self?.refresh(updateRotation: true) }
            self.searching = false
            if better { self.refresh(updateRotation: true) }
        }
    }

    // MARK: Rotation

    private func showRotation() { showFirstRotation(); showMixes() }

    /// One of the Rotations with its missing songs between those that play. What was taken out of the first one is out of all.
    private func entries(_ given: RotationState, artistKey: (Track) -> String) -> [Rotation.Entry] {
        var s = given
        s.excludedTrackIds = library.store.rotation.excludedTrackIds; s.refused = library.store.rotation.refused
        let list = Rotation.current(s, tracks: { library.track($0) }, preferences: library.store.mixPreferences, artistKey: artistKey)
        let out = Rotation.entries(s, songs: list) { [library, owned] i in
            owned.find(i).flatMap { library.track($0) }.flatMap { isHere($0) && !s.excludedTrackIds.contains($0.id) ? $0 : nil }
        }
        return out.count >= Rotation.minimum ? out : []
    }
    private static func playable(_ l: [Rotation.Entry]) -> [UUID] { l.compactMap { if case .song(let t) = $0 { return t.id }; return nil } }

    /// Gathers all mixes, decides which are on show, and passes new songs on to the playlists that follow a mix.
    private func showMixes() {
        let s = library.store.mixShelf, p = library.store.mixPreferences, resolver = resolver
        let key: (Track) -> String = { PrimaryArtist.key(resolver.resolve($0.albumArtist ?? $0.artist, explicit: $0.primaryArtist) ?? "") }
        let more = s.rotations.mapValues { entries($0, artistKey: key) }.filter { !$0.value.isEmpty }
        if more != moreRotations { moreRotations = more }
        var all: [String: MixItem] = [:]
        func add(_ id: String, _ name: (bold: String, light: String), _ about: String, _ ids: [UUID], count: Int? = nil) {
            guard !ids.isEmpty || (count ?? 0) > 0, p.states[id]?.removed != true else { return }
            let own = p.states[id]?.customTitle
            all[id] = MixItem(id: id, title: own ?? (id == SeemlessMix.rotation ? Rotation.name : "\(name.bold) \(name.light)"), bold: own ?? name.bold, light: own == nil ? name.light : "", about: about, trackIds: ids, count: count ?? ids.count)
        }
        if !rotationEntries.isEmpty { add(SeemlessMix.rotation, SeemlessMix.name(SeemlessMix.rotation)!, "Similar artists, one mood, one tempo. With songs you don’t have yet.", rotation.map(\.id), count: rotationEntries.count) }
        if p.enabled {
            for (id, l) in more {
                let what = id == SeemlessMix.fastRotation ? "The fast side of your Rotation, from 122 BPM." : id == SeemlessMix.slowRotation ? "The slow side of your Rotation, up to 98 BPM." : "A Rotation of its own for this part of your library."
                if let n = SeemlessMix.name(id) { add(id, n, what + " With songs you don’t have yet.", Self.playable(l), count: l.count) }
            }
            for m in SeemlessMix.allCases {
                let ids = (s.songs[m.rawValue] ?? []).filter { id in library.track(id).map { !$0.broken && !$0.disliked && !p.excludedTrackIds.contains(id) && isHere($0) } ?? false }
                add(m.rawValue, m.name, m.about, ids)
            }
            for m in mixes?.feed.mixes ?? [] {
                let light: String
                switch m.kind { case .daily: light = "Daily Mix"; case .onRepeat: light = "On Repeat"; case .rediscover: light = "Rediscover"; case .artist: light = "Artist Mix"; default: light = "Mix" }
                all[m.id] = MixItem(id: m.id, title: m.title, bold: p.states[m.id]?.customTitle ?? (m.kind == .artist ? m.title : m.generatedTitle), light: light, about: m.subtitle, trackIds: m.trackIds, count: m.trackIds.count)
            }
        }
        items = all
        let order = MixShelf.order(rotations: all.keys.filter { $0.hasPrefix(SeemlessMix.rotation) }.sorted(), others: (mixes?.feed.mixes ?? []).filter { $0.kind != .discoveries }.map(\.id),
                                   season: .init(month: LocalDate.today().month)).filter { all[$0] != nil }
        var next = s
        // a day counts only when the app is really open
        let day = UIApplication.shared.applicationState == .active || next.lastDay == 0 ? LocalDate.today().epochDay : next.lastDay
        let shown = next.show(order, keep: Set(library.playlists.compactMap { $0.mix?.id }), day: day).compactMap { all[$0] }, away = next.resting(order).compactMap { all[$0] }
        // before the mixes are made at launch there is nothing to judge
        if next != s, mixes?.feed.mixes.isEmpty == false || !p.enabled { library.store.mixShelf = next; library.scheduleSave() }
        if shown != shelf { shelf = shown }
        if away != resting { resting = away }
        updateSaved()
    }

    func mix(_ id: String) -> MixItem? { items[id] }
    /// The page of a mix was opened: it stays on show.
    func opened(_ id: String) {
        var s = library.store.mixShelf
        s.opened(id)
        if s != library.store.mixShelf { library.store.mixShelf = s; library.scheduleSave(); showMixes() }
    }

    /// Other songs now, because the user asked.
    func renew(_ id: String) {
        if id.hasPrefix(SeemlessMix.rotation) { refresh(updateRotation: true) } else { mixes?.reshuffle(id); refresh(remake: true) }
    }
    func bringBack(_ id: String) {
        library.store.mixShelf.bringBack(id); library.scheduleSave(); showMixes()
    }

    // MARK: saved mixes

    func savedPlaylist(_ id: String) -> Playlist? { library.playlists.first { $0.mix?.id == id } }
    /// Puts the mix among the playlists, where it keeps updating.
    @discardableResult func save(_ id: String) -> Playlist? {
        if let p = savedPlaylist(id) { return p }
        guard let m = items[id] else { return nil }
        let p = library.createPlaylist(m.title, trackIds: m.trackIds)
        library.followMix(p.id, MixLink(id: id, given: m.trackIds))
        return p
    }
    private func updateSaved() {
        for p in library.playlists {
            var q = p
            guard let id = p.mix?.id, let m = items[id], q.update(from: m.trackIds) else { continue }
            library.setSongs(q)
        }
    }

    private func showFirstRotation() {
        let resolver = resolver
        let list = Rotation.current(library.store.rotation, tracks: { library.track($0) }, preferences: library.store.mixPreferences,
                                    artistKey: { PrimaryArtist.key(resolver.resolve($0.albumArtist ?? $0.artist, explicit: $0.primaryArtist) ?? "") })
        let owned = owned, state = library.store.rotation
        let entries = Rotation.entries(state, songs: list) { [library] i in
            owned.find(i).flatMap { library.track($0) }.flatMap { isHere($0) && !state.excludedTrackIds.contains($0.id) ? $0 : nil }
        }
        let enough = entries.count >= Rotation.minimum
        let shown = enough ? entries.compactMap { e -> Track? in if case .song(let t) = e { return t }; return nil } : []
        if shown != rotation { rotation = shown }
        if (enough ? entries : []) != rotationEntries { rotationEntries = enough ? entries : [] }
        let tracked = Rotation.track(state.wanted, owned: owned, day: LocalDate.today().epochDay)
        if tracked != state.wanted { library.store.rotation.wanted = tracked; library.scheduleSave() }
        if wanted != tracked.reversed() { wanted = tracked.reversed() }
        let genre = library.store.rotation.direction.flatMap(GenreTaxonomy.genre(id:)), note = Rotation.explanation(library.store.rotation)
        if genre != rotationGenre { rotationGenre = genre }
        if note != rotationNote { rotationNote = note }
        if rotationUpdatedAt != library.store.rotation.updatedAt { rotationUpdatedAt = library.store.rotation.updatedAt }
    }

    var rotationGenreIsChosen: Bool { library.store.rotation.directionChosen }
    /// Nil: Rotation follows the listening again.
    func setRotationGenre(_ g: Genre?) {
        library.store.rotation.direction = g?.id; library.store.rotation.directionChosen = g != nil
        library.scheduleSave(); refresh(updateRotation: true)
    }

    func removeFromRotation(_ id: UUID) {
        library.store.rotation.excludedTrackIds.insert(id)
        library.scheduleSave(); showRotation()
    }
    /// A song of the catalogue the user does not want: it leaves Rotation and the list, and is not suggested again.
    func refuse(_ i: CatalogueItem) {
        library.store.rotation.refused.insert(i.id)
        library.store.rotation.wanted.removeAll { $0.id == i.id }
        library.scheduleSave(); showRotation()
    }
    /// Takes the songs that have arrived in the library off the list.
    func clearFound() { library.store.rotation.wanted.removeAll { $0.foundOn != nil }; library.scheduleSave(); showRotation() }
    func track(for i: CatalogueItem) -> Track? { owned.find(i).flatMap { library.track($0) } }

    var hasRotationExclusions: Bool { !library.store.rotation.excludedTrackIds.isEmpty || !library.store.rotation.refused.isEmpty }
    func allowAllInRotation() { library.store.rotation.excludedTrackIds = []; library.store.rotation.refused = []; library.scheduleSave(); refresh(updateRotation: true) }

    // MARK: Replay

    func replay(_ id: String) -> Replay? { replays.first { $0.id == id } }

    private let songKeys = Kept<Int, [String: UUID]>()
    /// A Replay's songs with the library song each one is (nil = no longer on this iPhone).
    func songs(_ r: Replay) -> [(song: Replay.Song, track: Track?)] {
        let byKey = songKeys.value(library.tracksVersion) {
            var l: [String: UUID] = [:]
            for t in library.tracks { l[TextKey.track(t.artist ?? t.albumArtist, t.title)] = t.id }
            return l
        }
        return Replays.tracks(r, byId: { library.track($0) }, byKey: byKey).map { s, t in (s, t.flatMap { isHere($0) ? $0 : nil }) }
    }

    /// The history was cleared: Replays are made from it, so they go with it. Milestones stay.
    func forgetReplays() { library.store.replays = [:]; replays = []; library.scheduleSave() }

    // MARK: Milestones

    static func inputs(_ tracks: [Track], _ records: [ListenRecord], _ loops: [SavedLoop]) -> MilestoneInputs {
        let saved = Dictionary(grouping: loops, by: \.trackId).values.compactMap { $0.map(\.createdAt).min() }.map { LocalDate.today(now: $0) }
        return MilestoneInputs(records: records, libraryAlbums: MilestoneInputs.albums(tracks), loopDates: saved)
    }

    /// After a listen. Checks never overlap: listens that end meanwhile share one more check, a little later
    /// (a short loop can finish a pass every few seconds).
    func checkMilestones() {
        // reached behind the music: told when the app is open again
        if ResourceGovernor.shared.inBackground { milestonesWaiting = true; return }
        if milestoneCheck { checkAgain = true; return }
        milestoneCheck = true
        let tracks = library.tracks, records = library.history.records, loops = library.loops, stored = library.store.milestones
        Self.queue.async { [weak self] in
            let states = Milestones.evaluate(Self.inputs(tracks, records, loops), stored: stored)
            DispatchQueue.main.async {
                guard let self else { return }
                let new = self.library.store.storeMilestones(states)
                if !new.isEmpty {
                    self.library.scheduleSave()
                    if self.library.settings.achievementNotices { self.celebrating += new.sorted { $0.milestone.tier > $1.milestone.tier } }
                }
                if states != self.milestones { self.milestones = states }
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self else { return }
                    self.milestoneCheck = false
                    if self.checkAgain { self.checkAgain = false; self.checkMilestones() }
                }
            }
        }
    }
}
