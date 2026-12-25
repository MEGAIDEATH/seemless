import SwiftUI
import SeemlessCore

/// Search across songs, albums, artists and playlists, with filters (accent- and case-insensitive,
/// like Android).
struct SearchView: View {
    enum Scope: String, CaseIterable { case all = "All", songs = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists" }
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var query = ""
    @State private var scope: Scope = .all
    @State private var favoritesOnly = false
    @State private var loopableOnly = false
    @State private var format: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Scope", selection: $scope) { ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            chip("Favourites", $favoritesOnly)
                            chip("Has a loop", $loopableOnly)
                            Menu {
                                Button("Any format") { format = nil }
                                ForEach(Array(Set(library.tracks.map(\.format))).sorted(), id: \.self) { f in Button(f) { format = f } }
                            } label: { Pill(text: format ?? "Format", color: format == nil ? Theme.secondaryText : Theme.accent) }
                        }
                    }
                }
                if q.isEmpty && !anyFilter {
                    Text("Search your songs, albums, artists and playlists.").foregroundStyle(Theme.secondaryText)
                } else {
                    if scope == .all || scope == .songs, !songs.isEmpty {
                        Section("Songs") {
                            ForEach(Array(songs.prefix(scope == .all ? 8 : 500).enumerated()), id: \.element.id) { i, t in
                                Button { player.play(songs, startAt: i, shuffle: false) } label: { TrackRow(track: t) }.buttonStyle(.plain)
                                    .contextMenu { TrackMenu(track: t) }
                            }
                        }
                    }
                    if scope == .all || scope == .albums, !albums.isEmpty {
                        Section("Albums") { ForEach(albums) { a in NavigationLink(a.name) { TrackListView(title: a.name, tracks: a.tracks) } } }
                    }
                    if scope == .all || scope == .artists, !artists.isEmpty {
                        Section("Artists") { ForEach(artists) { a in NavigationLink(a.name) { TrackListView(title: a.name, tracks: a.tracks) } } }
                    }
                    if scope == .all || scope == .playlists, !playlists.isEmpty {
                        Section("Playlists") { ForEach(playlists) { p in NavigationLink(p.name) { PlaylistDetailView(playlistId: p.id) } } }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, albums, artists, playlists")
            .navigationTitle("Search")
        }
    }

    private var q: String { TextKey.fold(query) }
    private var anyFilter: Bool { favoritesOnly || loopableOnly || format != nil }

    private func chip(_ label: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { Pill(text: label, color: on.wrappedValue ? Theme.accent : Theme.secondaryText) }.buttonStyle(.plain)
    }

    private var filtered: [Track] {
        library.tracks.filter { t in
            (!favoritesOnly || t.favorite) && (format == nil || t.format == format)
                && (!loopableOnly || (!t.unloopable && (t.selectedLoopId != nil || library.analysis(for: t.id)?.result.candidates.isEmpty == false)))
        }
    }
    private var songs: [Track] {
        filtered.filter { q.isEmpty || TextKey.fold("\($0.title) \($0.artist ?? "") \($0.album ?? "") \($0.genre ?? "")").contains(q) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
    private var albums: [TrackGroup] {
        var g: [String: [Track]] = [:]
        for t in filtered where q.isEmpty || TextKey.fold(t.displayAlbum).contains(q) { g[t.displayAlbum, default: []].append(t) }
        return g.map { TrackGroup(name: $0.key, artist: "", tracks: $0.value.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }) }.sorted { $0.name < $1.name }
    }
    private var artists: [TrackGroup] {
        var g: [String: [Track]] = [:]
        for t in filtered where q.isEmpty || TextKey.fold(t.displayArtist).contains(q) { g[t.albumArtist ?? t.displayArtist, default: []].append(t) }
        return g.map { TrackGroup(name: $0.key, artist: "", tracks: $0.value) }.sorted { $0.name < $1.name }
    }
    private var playlists: [Playlist] { library.playlists.filter { !q.isEmpty && TextKey.fold($0.name).contains(q) } }
}
