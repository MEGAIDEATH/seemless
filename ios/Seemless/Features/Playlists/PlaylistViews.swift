import SwiftUI
import SeemlessCore

/// Playlists (made by the user) and smart playlists (rules, kept up to date by themselves).
struct PlaylistsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @State private var creating = false
    @State private var newName = ""
    @State private var editingSmart: SmartPlaylist?

    var body: some View {
        let favOnly = library.settings.playlistFilterFavorites
        let sorted = LibrarySorter.playlists(library.playlists.filter { !favOnly || $0.favorite }, library.settings.sort(.playlists), seed: library.shuffleSeed)
        ThemedList(grouped: true) {
            Section {
                Button { newName = ""; creating = true } label: { Label("New Playlist", systemImage: "plus") }
                if favOnly && sorted.isEmpty {
                    Text("No favourite playlists yet. Tap the heart on a playlist to add it here.").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                ForEach(sorted) { p in
                    NavigationLink { PlaylistDetailView(playlistId: p.id) } label: {
                        HStack(spacing: 12) {
                            ArtworkImage(trackId: library.tracks(of: p).first { $0.hasArtwork }?.id, size: 48)
                            VStack(alignment: .leading) {
                                Text(p.name)
                                Text("\(p.trackIds.count) song\(p.trackIds.count == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer(minLength: 4)
                            PlaylistHeart(playlist: p)
                        }
                    }
                    .accessibilityIdentifier("playlist.\(p.name)")
                    .contextMenu { PlaylistMenu(playlist: p) }
                }
                .onDelete { for i in $0 { library.deletePlaylist(sorted[i].id) } }
            } header: { Text(favOnly ? "Favourite Playlists" : "Playlists") }
            Section("Smart Playlists") {
                Button { editingSmart = SmartPlaylist(id: UUID().uuidString, name: "", matchAll: true, rules: [SmartRule(.favorite, .is, "true")]) } label: {
                    Label("New Smart Playlist", systemImage: "wand.and.stars")
                }
                ForEach(library.allSmartPlaylists) { p in
                    NavigationLink { SmartPlaylistDetailView(playlist: p) } label: {
                        Label { Text(p.name) } icon: { Image(systemName: p.builtIn ? "gearshape.2" : "wand.and.stars").foregroundStyle(Theme.accent) }
                    }
                    .deleteDisabled(p.builtIn)
                }
                .onDelete { offsets in
                    let all = library.allSmartPlaylists
                    for i in offsets where !all[i].builtIn { library.deleteSmartPlaylist(all[i].id) }
                }
            }
        }
        .navigationTitle("Playlists")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                FavoritesFilterButton(on: Binding(get: { library.settings.playlistFilterFavorites }, set: { library.settings.playlistFilterFavorites = $0 }),
                                      what: "playlists")
                SortMenu(section: .playlists)
            }
        }
        .alert("New Playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") { library.createPlaylist(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $editingSmart) { SmartPlaylistEditor(playlist: $0) }
    }
}

struct PlaylistDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let playlistId: UUID
    @State private var renaming = false
    @State private var name = ""
    @State private var adding = false

    var body: some View {
        if let p = library.playlists.first(where: { $0.id == playlistId }) {
            let tracks = library.tracks(of: p)
            ThemedList {
                ShuffleHeader(tracks: tracks)
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    Button { player.play(tracks, startAt: i, shuffle: false) } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenu(track: t) }
                }
                .onDelete { library.removeFromPlaylist(p.id, at: $0) }
                .onMove { library.movePlaylistItems(p.id, from: $0, to: $1) }
            }
            .listStyle(.plain)
            .navigationTitle(p.name)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    PlaylistHeart(playlist: p)
                    EditButton()
                    Menu {
                        Button { adding = true } label: { Label("Add Songs", systemImage: "plus") }
                        Button { name = p.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button { player.addToQueue(p.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .alert("Rename Playlist", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") { library.renamePlaylist(p.id, name) }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $adding) { SongPicker { library.addToPlaylist(p.id, $0) } }
            .overlay { if tracks.isEmpty { Text("Add songs with the menu or from any song's “Add to Playlist”.").foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding() } }
        } else {
            Text("This playlist was deleted.").foregroundStyle(Theme.secondaryText)
        }
    }
}

/// Choose several songs.
struct SongPicker: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let done: ([UUID]) -> Void
    @State private var chosen: [UUID] = []
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(library.tracks.filter { query.isEmpty || TextKey.fold("\($0.title) \($0.artist ?? "")").contains(TextKey.fold(query)) }.sorted { $0.title < $1.title }) { t in
                Button {
                    if let i = chosen.firstIndex(of: t.id) { chosen.remove(at: i) } else { chosen.append(t.id) }
                } label: {
                    HStack {
                        TrackRow(track: t)
                        Image(systemName: chosen.contains(t.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.accent)
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .searchable(text: $query)
            .navigationTitle(chosen.isEmpty ? "Add Songs" : "\(chosen.count) Selected")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add") { done(chosen); dismiss() }.disabled(chosen.isEmpty) }
            }
        }
    }
}

struct SmartPlaylistDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let playlist: SmartPlaylist
    @State private var editing: SmartPlaylist?

    var body: some View {
        let current = library.allSmartPlaylists.first { $0.id == playlist.id } ?? playlist
        TrackListView(title: current.name, tracks: library.evaluate(current))
            .toolbar {
                if !current.builtIn { Button("Edit") { editing = current } }
            }
            .sheet(item: $editing) { SmartPlaylistEditor(playlist: $0) }
    }
}

struct SmartPlaylistEditor: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State var playlist: SmartPlaylist

    var body: some View {
        NavigationStack {
            ThemedForm {
                TextField("Name", text: $playlist.name)
                Picker("Songs that match", selection: $playlist.matchAll) { Text("all rules").tag(true); Text("any rule").tag(false) }
                Section("Rules") {
                    ForEach(playlist.rules.indices, id: \.self) { i in RuleRow(rule: $playlist.rules[i]) }
                        .onDelete { playlist.rules.remove(atOffsets: $0) }
                    Button { playlist.rules.append(SmartRule(.artist, .contains, "")) } label: { Label("Add Rule", systemImage: "plus") }
                }
                Section {
                    Picker("Sort", selection: $playlist.sort) { ForEach(SmartSort.allCases, id: \.self) { Text($0.label) } }
                    Stepper(playlist.limit == 0 ? "No limit" : "At most \(playlist.limit) songs", value: $playlist.limit, in: 0...1000, step: 25)
                }
                Section { Text("\(library.evaluate(playlist).count) songs match now").foregroundStyle(Theme.secondaryText) }
            }
            .navigationTitle("Smart Playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if playlist.name.trimmingCharacters(in: .whitespaces).isEmpty { playlist.name = "Smart Playlist" }
                        library.saveSmartPlaylist(playlist); dismiss()
                    }
                }
            }
        }
    }

    struct RuleRow: View {
        @ObservedObject var themeObserver = ThemeState.shared
        @Binding var rule: SmartRule
        var body: some View {
            VStack(alignment: .leading) {
                HStack {
                    Picker("Field", selection: $rule.field) { ForEach(SmartField.allCases, id: \.self) { Text($0.label) } }.labelsHidden()
                    Picker("Condition", selection: $rule.op) { ForEach(SmartOp.forKind(rule.field.kind), id: \.self) { Text($0.label) } }.labelsHidden()
                }
                switch rule.field.kind {
                case .flag:
                    Picker("Value", selection: $rule.value) { Text("Yes").tag("true"); Text("No").tag("false") }.pickerStyle(.segmented)
                case .choice:
                    Picker("Value", selection: $rule.value) { ForEach(LoopState.allCases, id: \.self) { Text($0.label).tag($0.rawValue) } }
                case .number:
                    TextField("Number", text: $rule.value).keyboardType(.decimalPad)
                case .text:
                    TextField("Text", text: $rule.value)
                }
            }
            .onChange(of: rule.field) { f in
                if !SmartOp.forKind(f.kind).contains(rule.op) { rule.op = SmartOp.forKind(f.kind)[0] }
                if f.kind == .flag { rule.value = "true" } else if f.kind == .choice { rule.value = LoopState.loopable.rawValue }
            }
        }
    }
}

/// The favourite heart for a playlist: toggles at once.
struct PlaylistHeart: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let playlist: Playlist
    var body: some View {
        Button { library.togglePlaylistFavorite(playlist.id) } label: {
            Image(systemName: playlist.favorite ? "heart.fill" : "heart")
                .foregroundStyle(playlist.favorite ? Theme.accent : Theme.secondaryText)
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(playlist.favorite ? "Remove \(playlist.name) from favourites" : "Add \(playlist.name) to favourites")
        .accessibilityIdentifier("playlistHeart.\(playlist.name)")
    }
}

struct PlaylistMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let playlist: Playlist
    var body: some View {
        let tracks = library.tracks(of: playlist)
        Button { player.play(tracks, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play") }.disabled(tracks.isEmpty)
        Button { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } } label: { Label("Shuffle", systemImage: "shuffle") }.disabled(tracks.isEmpty)
        Button { player.addToQueue(playlist.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { library.togglePlaylistFavorite(playlist.id) } label: {
            Label(playlist.favorite ? "Remove from Favourites" : "Add to Favourites", systemImage: playlist.favorite ? "heart.slash" : "heart")
        }
    }
}
