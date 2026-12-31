import Foundation
import Combine
import SeemlessCore

/// A list worked out on a background queue. The last result stays until the next one is there, and a result that is the
/// same as before redraws nothing. Main thread only.
final class PreparedList<Item: Equatable & Sendable>: ObservableObject {
    /// Nil until the first result.
    @Published private(set) var items: [Item]?
    private var key: AnyHashable?
    private var flag = CancellationFlag()

    /// `now`: small libraries are sorted at once, so that no page is drawn without its list.
    func ask(_ new: AnyHashable, now: Bool, on queue: DispatchQueue, _ make: @escaping @Sendable () -> [Item]) {
        guard new != key else { return }
        key = new
        flag.cancel()
        if now { show(make()); return }
        let f = CancellationFlag(), old = items
        flag = f
        queue.async { [weak self] in
            // the very first result is shown even when a newer one is already asked for
            if f.isCancelled, old != nil { return }
            let made = make(), same = made == old
            DispatchQueue.main.async {
                guard let self, !f.isCancelled || self.items == nil else { return }
                if !same || self.items == nil { self.show(made) }
            }
        }
    }

    /// Takes out what is gone, before the next result is there.
    func keep(_ stays: (Item) -> Bool) { if let l = items, !l.allSatisfy(stays) { items = l.filter(stays) } }
    func clear() { flag.cancel(); key = nil; if items != nil { items = nil } }

    private func show(_ l: [Item]) { if l != items { items = l } }
}

/// The library in the order its pages show it. It is sorted in the background as soon as the library or the chosen order
/// changes, not when a page opens, so every page opens with its list ready however many songs there are.
final class SortedLists {
    let songs = PreparedList<UUID>(), albums = PreparedList<AlbumSummary>(), artists = PreparedList<ArtistSummary>()
    static let queue = DispatchQueue(label: "Seemless sorted lists", qos: .userInitiated)

    private struct Key: Hashable { let generation: Int, order: SortPreference, seed: UInt64, only: [String]? }

    /// At launch the songs do not wait for albums and artists to be found.
    func prepareSongs(_ tracks: [Track], _ s: PlayerSettings, seed: UInt64) {
        let order = s.sort(.songs)
        songs.ask(Key(generation: -1, order: order, seed: 0, only: nil), now: false, on: Self.queue) { LibrarySorter.songs(tracks, order, seed: seed).map(\.id) }
    }

    func prepare(_ index: LibraryIndex, _ s: PlayerSettings, seed: UInt64, favoriteAlbums: [FavoriteAlbum], favoriteArtists: [FavoriteArtist]) {
        let now = index.tracks.count < 1500, g = index.generation
        func seedFor(_ p: SortPreference) -> UInt64 { p.key == .random ? seed : 0 }
        let songOrder = s.sort(.songs), albumOrder = s.sort(.albums), artistOrder = s.sort(.artists)
        songs.ask(Key(generation: g, order: songOrder, seed: seedFor(songOrder), only: nil), now: now, on: Self.queue) {
            LibrarySorter.songs(Array(index.tracks.values), songOrder, seed: seed).map(\.id)
        }
        let someAlbums = s.albumFilterFavorites ? favoriteAlbums.map(\.key) : nil
        albums.ask(Key(generation: g, order: albumOrder, seed: seedFor(albumOrder), only: someAlbums), now: now, on: Self.queue) {
            var l = Array(index.albums.values)
            if let someAlbums { let keys = Set(someAlbums); l = l.filter { keys.contains($0.id.raw) } }
            return LibrarySorter.albums(l, albumOrder, seed: seed)
        }
        let someArtists = s.artistFilterFavorites ? favoriteArtists.map(\.key) : nil
        artists.ask(Key(generation: g, order: artistOrder, seed: seedFor(artistOrder), only: someArtists), now: now, on: Self.queue) {
            var l = Array(index.artists.values)
            if let someArtists { let keys = Set(someArtists); l = l.filter { keys.contains($0.id.raw) } }
            return LibrarySorter.artists(l, artistOrder, seed: seed)
        }
    }
}

/// Remembers one answer for as long as the question stays the same: views are drawn again for many reasons, and what goes
/// through the whole library must not be worked out each time.
final class Kept<Key: Equatable, Value> {
    private var last: (key: Key, value: Value)?
    func value(_ k: Key, _ make: () -> Value) -> Value {
        if let last, last.key == k { return last.value }
        let v = make()
        last = (k, v)
        return v
    }
}

/// The songs that match what is typed, found in the background, in the order the list has.
final class SongFilter: ObservableObject {
    let found = PreparedList<UUID>()
    private var bag: AnyCancellable?
    private static let queue = DispatchQueue(label: "Seemless song filter", qos: .userInitiated)
    private struct Key: Hashable { let text: String, generation: Int, list: Int }
    init() { bag = found.objectWillChange.sink { [weak self] in self?.objectWillChange.send() } }

    func look(for query: String, in ids: [UUID], _ index: LibraryIndex) {
        let words = TextKey.fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { found.clear(); return }
        found.ask(Key(text: words.joined(separator: " "), generation: index.generation, list: ids.hashValue), now: ids.count < 1500, on: Self.queue) {
            ids.filter { id in let t = index.searchText[id] ?? ""; return words.allSatisfy { t.contains($0) } }
        }
    }
}
