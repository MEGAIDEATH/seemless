import Foundation
import SeemlessCore

/// Finds what Rotation needs from outside the library: who is similar to the artists the user listens to, popular
/// songs of those artists, and how fast the songs are. Runs at most once a day, only with Online Discovery on and
/// Battery Saver off. Artist names and public identifiers are sent, never what was listened to. What was found is
/// kept, so Rotation stays as it is without a connection.
final class RotationFinder {
    struct Found: Codable {
        /// Similar artists by artist key: their names.
        var similar: [String: [String]] = [:]
        var items: [CatalogueItem] = []
        /// Measured from previews, by `CatalogueItem.id`. 0: no steady beat.
        var tempo: [String: Double] = [:]
        /// The day each direction (a genre id, or "" for all) was last asked for.
        var asked: [String: Int]? = nil

        var similarKeys: [String: Set<String>] { similar.mapValues { Set($0.map(PrimaryArtist.key)) } }
        var candidates: [Rotation.Candidate] { items.map { i in .init(item: i, bpm: tempo[i.id].flatMap { $0 > 0 ? $0 : nil }) } }
    }
    private(set) var found: Found
    private(set) var working = false
    private let library: LibraryModel
    private weak var pages: ArtistPageService?
    private let file: URL
    private static let artists = 10, perArtist = 6, previewsADay = 40

    init(library: LibraryModel, pages: ArtistPageService?) {
        self.library = library; self.pages = pages
        file = library.store.directory.appendingPathComponent("rotation-found.json")
        found = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.seemless.decode(Found.self, from: $0) } ?? Found()
    }

    @MainActor private var may: Bool { library.settings.onlineDiscovery && ResourceGovernor.shared.policy.allowsDeferrable }

    @MainActor func isDue(_ s: RotationState, today: LocalDate = .today()) -> Bool {
        may && !working && pages != nil && !library.tracks.isEmpty && found.asked?[s.direction ?? ""] != today.epochDay
    }

    /// True when there is something new to choose from. `step`: songs are there, their tempos are still being measured.
    @MainActor func gather(_ given: Rotation.Input, state: RotationState, previews: Int = previewsADay, step: @escaping () -> Void) async -> Bool {
        guard !working, let pages else { return false }
        working = true
        defer { working = false }
        let before = Set(found.items.map(\.id)), knownTempos = found.tempo.count
        var input = given, asked = Set<String>(), lists: [[CatalogueItem]] = []
        let owned = OwnedSongs(library.tracks), earlier = found.items
        // the services want pauses between questions, so all of it takes a few minutes: first the three artists heard
        // most, which already gives Rotation its songs, then the others
        for limit in [3, Self.artists] {
            let now = input, heard = await Task.detached(priority: .utility) { Rotation.artistsToAsk(now, state: state, limit: limit).heard }.value
            for k in heard where asked.insert("near " + k).inserted {
                guard may, let name = library.index.artists[ArtistID(k)]?.name else { continue }
                await pages.loadSimilar(OnlineArtist(name: name))
                let l = (pages.pages[k]?.similar ?? []).filter { $0.basis != .genre }.map(\.name)
                if !l.isEmpty { found.similar[k] = l }
            }
            input.similar = found.similarKeys
            let then = input, ask = await Task.detached(priority: .utility) { Rotation.artistsToAsk(then, state: state) }.value
            let names = Dictionary(found.similar.values.joined().map { (PrimaryArtist.key($0), $0) }, uniquingKeysWith: { a, _ in a })
            for k in ask.similar.prefix(limit == 3 ? 6 : .max) + (limit == 3 ? [] : ask.heard.prefix(4)) where asked.insert(k).inserted {
                guard may, let name = names[k] ?? library.index.artists[ArtistID(k)]?.name else { continue }
                let songs = await pages.popularSongs(name: name, key: k, catalogueId: nil)
                lists.append(Array(songs.filter { PrimaryArtist.sameLead($0.artist ?? "", name) && owned.find($0) == nil && !state.refused.contains($0.id) }.prefix(Self.perArtist)))
            }
            var items: [CatalogueItem] = [], seen = Set<String>()
            for i in 0..<Self.perArtist { for l in lists where i < l.count { if seen.insert(l[i].id).inserted { items.append(l[i]) } } }
            // of earlier days as many as keep the choice wide without growing for ever
            found.items = items + earlier.filter { !seen.contains($0.id) && owned.find($0) == nil }.prefix(300)
            if !Set(items.map(\.id)).isSubset(of: before) { save(); step() }
        }
        // without an answer it is tried again next time
        guard lists.contains(where: { !$0.isEmpty }) else { save(); return false }
        found.asked = (found.asked ?? [:]).filter { $0.value >= LocalDate.today().epochDay - 7 }
        found.asked?[state.direction ?? ""] = LocalDate.today().epochDay
        let kept = Set(found.items.map(\.id)).union(state.missing.map(\.id))
        found.tempo = found.tempo.filter { kept.contains($0.key) }
        save()

        var measured = 0, failures = 0
        for i in found.items where found.tempo[i.id] == nil {
            guard may, measured < previews, failures < 3 else { break }
            do { found.tempo[i.id] = try await Previews.tempo(i); measured += 1 } catch { failures += 1 }
        }
        if measured > 0 { save() }
        return measured > 0 || found.tempo.count != knownTempos
    }

    private func save() { if let d = try? JSONEncoder.seemless.encode(found) { try? d.write(to: file, options: .atomic) } }

    // MARK: the user's own songs

    /// Measures the tempo of songs Rotation could use, a few a day and one at a time, when the iPhone has nothing better to do.
    func measureOwn(_ ids: [UUID]) {
        guard !UITestSeed.isActive else { return }
        let library = library
        for id in ids {
            guard let t = library.track(id), t.mixAnalysis == nil, library.isAvailable(t) else { continue }
            let url = library.fileURL(t)
            ResourceGovernor.shared.work.submit(key: "tempo-\(id.uuidString)", priority: .scan, delay: 20) { flag in
                do {
                    let m = try MixAnalyzer.analyze(Decoders.factory(url), cancel: flag)
                    DispatchQueue.main.async { library.updateFromPlayback(id) { if $0.mixAnalysis == nil { $0.mixAnalysis = m } } }
                } catch is AnalysisCancelledError { return false } catch { Diagnostics.shared.log.record(.background, "tempo analysis failed", track: id, error: error) }
                return true
            }
        }
    }
}
