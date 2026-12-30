import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// Playlists made by the user (grid or list, remembered) and, apart from them, smart playlists that
/// keep themselves up to date.
struct PlaylistsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @State private var creating = false
    @State private var newName = ""
    @State private var editingSmart: SmartPlaylist?
    @State private var importingPackage = false
    @State private var pendingDelete: Playlist?
    @EnvironmentObject var collections: PersonalCollections
    @State private var openMix: String?

    var body: some View {
        let kind = library.settings.playlistKind
        Group {
            if kind == .smart { smartList }
            else if library.settings.playlistLayout == .grid { grid }
            else { list }
        }
        .navigationTitle("Playlists")
        .navigationDestination(isPresented: Binding(get: { openMix != nil }, set: { if !$0 { openMix = nil } })) { if let openMix { MixPage(id: openMix) } }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if kind == .playlists {
                    Button {
                        library.settings.playlistLayout = library.settings.playlistLayout == .grid ? .list : .grid
                    } label: { Image(systemName: library.settings.playlistLayout == .grid ? "list.bullet" : "square.grid.2x2") }
                    .accessibilityLabel(library.settings.playlistLayout == .grid ? "Show as List" : "Show as Grid")
                    .accessibilityIdentifier("playlists.layout")
                    FavoritesFilterButton(on: Binding(get: { library.settings.playlistFilterFavorites }, set: { library.settings.playlistFilterFavorites = $0 }),
                                          what: "playlists")
                    SortMenu(section: .playlists)
                }
                Menu {
                    Button { newName = ""; creating = true } label: { Label("New Playlist", systemImage: "music.note.list") }
                    Button { newSmart() } label: { Label("New Smart Playlist", systemImage: "wand.and.stars") }
                    Button { importingPackage = true } label: { Label("Import Playlist…", systemImage: "square.and.arrow.down") }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("New Playlist")
                .accessibilityIdentifier("playlists.new")
            }
        }
        .alert("New Playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") { library.createPlaylist(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(pendingDelete?.name ?? "")”?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { if let p = pendingDelete { library.deletePlaylist(p.id) }; pendingDelete = nil }
        } message: { Text("The songs stay in your library.") }
        .sheet(item: $editingSmart) { SmartPlaylistEditor(playlist: $0) }
        .fileImporter(isPresented: $importingPackage, allowedContentTypes: SharePackageType.all + SongListImportView.types) { r in
            if case .success(let url) = r { library.pendingShareImport = url }
        }
    }

    private var sorted: [Playlist] {
        let favOnly = library.settings.playlistFilterFavorites
        return LibrarySorter.playlists(library.playlists.filter { !favOnly || $0.favorite }, library.settings.sort(.playlists), seed: library.shuffleSeed)
    }

    private var kindPicker: some View {
        Picker("Show", selection: Binding(get: { library.settings.playlistKind }, set: { library.settings.playlistKind = $0 })) {
            ForEach(PlaylistKind.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("playlists.kind")
    }

    @ViewBuilder private var emptyNote: some View {
        if library.settings.playlistFilterFavorites {
            EmptyFilterNote(text: "No favourite playlists yet. Make a playlist a favourite from its menu.")
        } else {
            VStack(spacing: 12) {
                Image(systemName: "music.note.list").font(.largeTitle).foregroundStyle(Theme.secondaryText)
                Text("No playlists yet.").font(.subheadline).foregroundStyle(Theme.secondaryText)
                Button("New Playlist") { newName = ""; creating = true }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity).padding(32)
        }
    }

    private var grid: some View {
        let list = sorted
        return ScrollView {
            kindPicker.padding(.horizontal, 16).padding(.top, 8)
            madeForYou.padding(.top, 8)
            if list.isEmpty { emptyNote }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                ForEach(list) { p in
                    NavigationLink { PlaylistDetailView(playlistId: p.id) } label: { PlaylistCard(playlist: p) }
                        .buttonStyle(.plain)
                        .contextMenu { PlaylistMenu(playlist: p, onDelete: { pendingDelete = p }) }
                        .accessibilityIdentifier("playlist.\(p.name)")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .themedBackground()
    }

    private var list: some View {
        let list = sorted
        return ThemedList {
            kindPicker.listRowSeparator(.hidden)
            madeForYou.listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden)
            if list.isEmpty { emptyNote.listRowSeparator(.hidden) }
            ForEach(list) { p in
                NavigationLink { PlaylistDetailView(playlistId: p.id) } label: {
                    HStack(spacing: 12) {
                        PlaylistArtwork(playlist: p, size: p.mix == nil ? 56 : 88, corner: p.mix == nil ? 6 : 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).lineLimit(1)
                            Text(PlaylistCard.count(p)).font(.subheadline).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer(minLength: 4)
                        PlaylistHeart(playlist: p)
                    }
                }
                .accessibilityIdentifier("playlist.\(p.name)")
                .contextMenu { PlaylistMenu(playlist: p, onDelete: { pendingDelete = p }) }
            }
            .onDelete { for i in $0 { library.deletePlaylist(list[i].id) } }
        }
        .listStyle(.plain)
    }

    /// Seemless's own mixes: above the user's playlists, among them only when they were added.
    @ViewBuilder private var madeForYou: some View {
        if !library.settings.playlistFilterFavorites, !collections.shelf.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Made for You").font(.title3.weight(.bold)).padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
                MixShelfRow(size: 230, prefix: "playlists") { openMix = $0 }
            }
        }
    }

    private var smartList: some View {
        ThemedList {
            kindPicker.listRowSeparator(.hidden)
            madeForYou.listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden)
            Button { newSmart() } label: { Label("New Smart Playlist", systemImage: "wand.and.stars") }
            ForEach(library.allSmartPlaylists) { p in
                NavigationLink { SmartPlaylistDetailView(playlist: p) } label: {
                    Label { Text(p.name) } icon: { Image(systemName: p.builtIn ? "gearshape.2" : "wand.and.stars").foregroundStyle(Theme.accent) }
                }
                .accessibilityIdentifier("smartPlaylist.\(p.name)")
                .deleteDisabled(p.builtIn)
            }
            .onDelete { offsets in
                let all = library.allSmartPlaylists
                for i in offsets where !all[i].builtIn { library.deleteSmartPlaylist(all[i].id) }
            }
        }
        .listStyle(.plain)
    }

    private func newSmart() {
        editingSmart = SmartPlaylist(id: UUID().uuidString, name: "", matchAll: true, rules: [SmartRule(.favorite, .is, "true")])
    }
}

/// A playlist: its artwork from edge to edge under the status bar, the name over it, Play and Shuffle, the songs, and
/// below them how many there are and how long they last. The page has the artwork's colour.
struct PlaylistDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let playlistId: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var adding = false
    @State private var deleting = false
    @State private var editingTrack: Track?
    @State private var trackInfo: Track?
    @State private var artColor: UIColor?
    @ObservedObject private var own = OwnArtwork.shared

    var body: some View {
        if let p = library.playlists.first(where: { $0.id == playlistId }) {
            let tracks = library.tracks(of: p)
            let page = artColor.map { Color(AccentExtraction.page($0, dark: Theme.isDark)) }
            let tint = artColor.map { ThemeState.shared.readable($0) } ?? Theme.accent
            List {
                Group {
                    hero(p, page ?? Theme.background).listRowInsets(EdgeInsets())
                    if !tracks.isEmpty {
                        PlayShuffleButtons(tint: tint, play: { player.play(tracks, startAt: 0, shuffle: false) },
                                           shuffle: { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) })
                    }
                    if p.mix != nil {
                        Label("Keeps updating with its mix. Songs you add stay, songs you remove stay away.", systemImage: "arrow.triangle.2.circlepath").font(.footnote).foregroundStyle(Theme.secondaryText)
                            .accessibilityIdentifier("playlist.follows")
                    }
                    if let d = p.details { Text(d).font(.subheadline).foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading) }
                    if tracks.isEmpty {
                        Text("Add songs with the menu or from any song's “Add to Playlist”.").foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding()
                    }
                }
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    PlaylistTrackRow(track: t, onPlay: { player.play(tracks, startAt: i, shuffle: false) }, onEdit: { editingTrack = t }, onInfo: { trackInfo = t })
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                }
                .onDelete { library.removeFromPlaylist(p.id, at: $0) }
                .onMove { library.movePlaylistItems(p.id, from: $0, to: $1) }
                if !tracks.isEmpty { ListLength(tracks: tracks).listRowBackground(Color.clear) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .tint(tint)
            .background { if let page { page.ignoresSafeArea() } }
            .themedBackground()
            .ignoresSafeArea(edges: .top)
            .task(id: "\(library.playlistArtwork(p).first?.uuidString ?? "-")\(library.artworkRevision)") {
                if p.artworkId == nil, let m = p.mix { artColor = MixCoverCache.color(m.id); return }
                guard let id = library.playlistArtwork(p).first else { artColor = nil; return }
                let store = library.artworkStore
                artColor = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
            }
            .navigationTitle(p.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                // the name stays the navigation bar's title (for VoiceOver and tests) but is not drawn over the artwork
                ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    PlaylistHeart(playlist: p, onArtwork: true)
                    // iOS 26 puts it on its own glass and drops the dark capsule, on which white could be read
                    if #available(iOS 26.0, *) { EditButton().tint(Theme.accent) }
                    else { EditButton().font(.subheadline.weight(.semibold)).tint(.white).padding(.horizontal, 12).frame(height: 34).background(Capsule().fill(.black.opacity(0.45))) }
                    Menu {
                        PlaylistMenu(playlist: p, onAddMusic: { adding = true }, onRename: { name = p.name; renaming = true }, onDelete: { deleting = true })
                    } label: {
                        Image(systemName: "ellipsis").font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.45)))
                    }
                    .accessibilityLabel("Playlist actions")
                    .accessibilityIdentifier("playlist.menu")
                }
            }
            .alert("Rename Playlist", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") { library.renamePlaylist(p.id, name) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete “\(p.name)”?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive) { library.deletePlaylist(p.id); dismiss() }
            } message: { Text("Its songs stay in your library.") }
            .sheet(isPresented: $adding) { AddToPlaylistSheet(playlistId: p.id) }
            .sheet(item: $editingTrack) { TagEditorView(trackId: $0.id) }
            .sheet(item: $trackInfo) { TrackInfoView(trackId: $0.id) }
        } else {
            Text("This playlist was deleted.").foregroundStyle(Theme.secondaryText)
        }
    }

    private func hero(_ p: Playlist, _ page: Color) -> some View {
        let ids = library.playlistArtwork(p), subject = OwnArtwork.Subject.playlist(p.id)
        let picture: HeaderPicture
        if p.artworkId != nil {
            if let u = own.picture(subject) { picture = .file(u) } else { picture = .song(p.artworkId) }
        } else if let c = p.cover { picture = .mix(c.id) } else { picture = .covers(ids) }
        return Button { library.openPlaylistEditor(p.id, .artwork) } label: {
            MeltHeader(picture: picture, clip: p.artworkId == nil ? nil : own.clip(subject), aspect: p.artworkId == nil ? 1 : own.aspect(subject), page: page) {
                Text(p.name).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.bottom, 10)
                    .hidden()   // only the room for the name, which lies over the button
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Edit artwork of \(p.name)").accessibilityIdentifier("playlist.artwork")
        .overlay(alignment: .bottom) {
            Text(p.name).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.bottom, 10)
                .allowsHitTesting(false).accessibilityAddTraits(.isHeader).accessibilityIdentifier("playlist.title")
        }
        .frame(maxWidth: .infinity)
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
        TrackListView(title: current.name, tracks: library.evaluate(current), showsLength: true)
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
    /// White on a dark circle, over a picture.
    var onArtwork = false
    var body: some View {
        Button { library.togglePlaylistFavorite(playlist.id) } label: {
            Image(systemName: playlist.favorite ? "heart.fill" : "heart").font(onArtwork ? .subheadline.weight(.semibold) : .body)
                .foregroundStyle(onArtwork ? Color.white : playlist.favorite ? Theme.accent : Theme.secondaryText)
                .frame(width: onArtwork ? 34 : 36, height: onArtwork ? 34 : 36).contentShape(Rectangle())
                .background { if onArtwork { Circle().fill(.black.opacity(0.45)) } }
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
    /// Only on the playlist's own page.
    var onAddMusic: (() -> Void)? = nil
    /// Without it the editor opens at the name.
    var onRename: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var body: some View {
        let tracks = library.tracks(of: playlist)
        if let onAddMusic { Button(action: onAddMusic) { Label("Add Music", systemImage: "plus") }.accessibilityIdentifier("playlist.addMusic") }
        Button { player.play(tracks, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play") }.disabled(tracks.isEmpty)
        Button { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } } label: { Label("Shuffle", systemImage: "shuffle") }.disabled(tracks.isEmpty)
        Button { player.addToQueue(playlist.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { library.togglePlaylistFavorite(playlist.id) } label: {
            Label(playlist.favorite ? "Remove from Favourites" : "Add to Favourites", systemImage: playlist.favorite ? "heart.slash" : "heart")
        }
        Section {
            Button { library.openPlaylistEditor(playlist.id) } label: { Label("Edit Playlist…", systemImage: "slider.horizontal.3") }
                .accessibilityIdentifier("playlist.edit")
            Button { library.openPlaylistEditor(playlist.id, .artwork) } label: { Label("Change Artwork…", systemImage: "photo") }
            Button { if let onRename { onRename() } else { library.openPlaylistEditor(playlist.id, .name) } } label: { Label("Rename…", systemImage: "pencil") }
            Button { library.openPlaylistEditor(playlist.id, .details) } label: { Label("Edit Description…", systemImage: "text.alignleft") }
        }
        Button { library.pendingShare = .playlist(playlist.id) } label: { Label("Share Playlist…", systemImage: "square.and.arrow.up") }
            .accessibilityIdentifier("playlist.share")
        Menu {
            ForEach(SongList.Format.allCases) { f in Button(f.label) { export(f) } }
        } label: { Label("Export Song List", systemImage: "list.bullet.rectangle") }
            .disabled(tracks.isEmpty).accessibilityIdentifier("playlist.exportList")
        if playlist.mix != nil { Button { library.followMix(playlist.id, nil) } label: { Label("Stop Updating", systemImage: "pause.circle") } }
        if let onDelete { Button(role: .destructive, action: onDelete) { Label("Delete Playlist", systemImage: "trash") } }
    }

    private func export(_ f: SongList.Format) {
        do { library.pendingFile = try FilesExporter.songList(playlist, as: f, library: library) } catch { library.notice = "The export failed: \(error.localizedDescription)" }
    }
}
