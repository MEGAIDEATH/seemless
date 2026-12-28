import Foundation
import Combine
import SeemlessCore

/// What Seemless makes from the user's own listening: Rotation, the monthly and yearly Replays, and
/// Milestones. Worked out off the main thread after the history or the library changed (at most once a
/// minute while music plays), and kept until then, so opening a page never recomputes anything.
final class PersonalCollections: ObservableObject {
    @Published private(set) var rotation: [Track] = []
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
    private var bag: Set<AnyCancellable> = []
    private var generation = 0, milestoneCheck = false, checkAgain = false

    init(library: LibraryModel, artistInfo: ArtistInfoService? = nil) {
        self.library = library; self.artistInfo = artistInfo
        let listened = library.$historyVersion.dropFirst().map { _ in () }.throttle(for: .seconds(60), scheduler: DispatchQueue.main, latest: true)
        library.contentChanged.merge(with: listened).debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }.store(in: &bag)
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func refresh(updateRotation force: Bool = false) {
        generation += 1
        let gen = generation
        let tracks = library.tracks, records = library.history.records, stored = library.store.replays, earned = library.store.milestones
        let state = library.store.rotation, preferences = library.store.mixPreferences
        let followed = Set(library.store.followedArtists.map(\.key)), loops = library.loops
        let artistGenres = artistInfo?.artistGenres ?? [:]
        let files = tracks.map { ($0.id, library.fileURL($0)) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let today = LocalDate.today()
            let replays = Replays.all(records, today: today, stored: stored)
            let milestones = Milestones.evaluate(Self.inputs(tracks, records, loops), stored: earned)
            var next: RotationState?
            if force || Rotation.isDue(state, listens: records.reduce(0) { $0 + ($1.genuine ? 1 : 0) }, now: Date()) {
                let fm = FileManager.default
                let here = Set(files.filter { fm.fileExists(atPath: $0.1.path) }.map(\.0))
                next = Rotation.update(state, .init(tracks: tracks, history: records, preferences: preferences, followedArtistKeys: followed, available: here, artistGenres: artistGenres))
            }
            let directions = Rotation.directions(tracks: tracks, artistGenres: artistGenres)
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.rotationGenres = directions.map(\.genre)
                let finished = Replays.finished(replays)
                var save = false
                if finished != self.library.store.replays { self.library.store.replays = finished; save = true }
                if let next, next != self.library.store.rotation { self.library.store.rotation = next; save = true }
                if save { self.library.scheduleSave() }
                if replays != self.replays { self.replays = replays }
                if milestones != self.milestones { self.milestones = milestones }
                self.showRotation()
            }
        }
    }

    // MARK: Rotation

    private func showRotation() {
        let resolver = PrimaryArtist(tracks: library.tracks)
        let list = Rotation.current(library.store.rotation, tracks: { library.track($0) }, preferences: library.store.mixPreferences,
                                    artistKey: { PrimaryArtist.key(resolver.resolve($0.albumArtist ?? $0.artist, explicit: $0.primaryArtist) ?? "") })
        let shown = list.count >= Rotation.minimum ? list : []
        if shown != rotation { rotation = shown }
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
    var hasRotationExclusions: Bool { !library.store.rotation.excludedTrackIds.isEmpty }
    func allowAllInRotation() { library.store.rotation.excludedTrackIds = []; library.scheduleSave(); refresh(updateRotation: true) }

    // MARK: Replay

    func replay(_ id: String) -> Replay? { replays.first { $0.id == id } }

    /// A Replay's songs with the library song each one is (nil = no longer on this iPhone).
    func songs(_ r: Replay) -> [(song: Replay.Song, track: Track?)] {
        var byKey: [String: UUID] = [:]
        for t in library.tracks { byKey[TextKey.track(t.artist ?? t.albumArtist, t.title)] = t.id }
        return Replays.tracks(r, byId: { library.track($0) }, byKey: byKey).map { s, t in (s, t.flatMap { library.isAvailable($0) ? $0 : nil }) }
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
        if milestoneCheck { checkAgain = true; return }
        milestoneCheck = true
        let tracks = library.tracks, records = library.history.records, loops = library.loops, stored = library.store.milestones
        DispatchQueue.global(qos: .utility).async { [weak self] in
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
