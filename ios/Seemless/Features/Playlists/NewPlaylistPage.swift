import SwiftUI
import SeemlessCore

/// Creating a playlist on one page: its picture, name, description and songs. It looks like the page for a new smart
/// playlist. Nothing is saved before Create.
struct NewPlaylistPage: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var details = ""
    @State private var songs: [UUID] = []
    @State private var picture: PickedArtwork?
    @State private var tint: Color?
    @State private var adding = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    pictureButtons
                    description
                    songList
                }
                .padding(.horizontal, 16).padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(alignment: .top) { wash }
            .themedBackground()
            .navigationTitle("New Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create") { create() }.fontWeight(.semibold).accessibilityIdentifier("newPlaylist.create") }
            }
            .task(id: covers.first) { await loadTint() }
            // pulled down by accident, the page would take everything with it: Cancel stays
            .interactiveDismissDisabled(!name.isEmpty || !details.isEmpty || !songs.isEmpty || picture != nil)
            .sheet(isPresented: $adding) { SongPicker { ids in songs = songs + PlaylistAdding.newTracks(ids, existing: songs) }.environmentObject(library) }
            .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; dismiss() } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
        .tint(Theme.accent)
    }

    /// Up to four different covers of the chosen songs, as the playlist will show them.
    private var covers: [UUID] { library.playlistArtwork(Playlist(name: "", trackIds: songs)) }

    private var wash: some View {
        LinearGradient(colors: [(tint ?? Theme.accent).opacity(Theme.isDark ? 0.5 : 0.3), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: 460).ignoresSafeArea(edges: .top).allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.5), value: tint)
    }

    private var header: some View {
        VStack(spacing: 14) {
            Group {
                if let picture {
                    Image(uiImage: picture.preview).resizable().scaledToFill().frame(width: 190, height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityLabel("The playlist’s picture")
                } else {
                    SmartCover(covers: covers, tint: tint ?? Theme.accent, icon: "music.note.list", signed: false)
                }
            }
            .frame(width: 190, height: 190)
            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            TextField("Name", text: $name)
                .font(.title2.weight(.bold)).multilineTextAlignment(.center).submitLabel(.done)
                .accessibilityIdentifier("newPlaylist.name")
        }
        .padding(.top, 12)
    }

    private var pictureButtons: some View {
        VStack(alignment: .leading, spacing: 14) {
            ArtworkPickButtons(id: "newPlaylist") { picture = $0 }
            if picture != nil { Button(role: .destructive) { picture = nil } label: { Label("Remove Picture", systemImage: "trash") } }
        }
        .modifier(PageCard())
    }

    private var description: some View {
        TextField("Description", text: $details, axis: .vertical).lineLimit(2...6)
            .accessibilityIdentifier("newPlaylist.details")
            .modifier(PageCard())
    }

    private var songList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Songs").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if !songs.isEmpty { Text(length).font(.subheadline).foregroundStyle(Theme.secondaryText) }
            }
            LazyVStack(spacing: 10) { ForEach(songs, id: \.self) { id in if let t = library.track(id) { row(t) } } }
            Button { adding = true } label: {
                Label("Add Songs", systemImage: "plus").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accent).accessibilityIdentifier("newPlaylist.addSongs")
        }
    }

    private var length: String {
        let list = songs.compactMap { library.track($0) }
        return AlbumFacts.length(count: list.count, durationMs: list.reduce(0) { $0 + $1.durationMs })
    }

    private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: t.id, size: 44, corner: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).lineLimit(1)
                Text(t.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { songs.removeAll { $0 == t.id } } label: {
                Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.white, .red).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Remove \(t.title)")
        }
    }

    private func create() {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = library.createPlaylist(typed.isEmpty ? "New Playlist" : typed, trackIds: songs)
        if !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { library.editPlaylist(p.id, name: p.name, details: details) }
        do {
            if let picture {
                try library.setPlaylistArtwork(p.id, picture.square)
                try OwnArtwork.shared.keep(.playlist(p.id), picture)
            }
            dismiss()
        } catch { message = "The playlist was created, but its picture could not be saved: \(error.localizedDescription)" }
    }

    private func loadTint() async {
        guard let id = covers.first else { tint = nil; return }
        let store = library.artworkStore
        let c = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
        guard !Task.isCancelled else { return }
        tint = c.map { Color($0) }
    }
}

/// A card as wide as the page.
private struct PageCard: ViewModifier {
    @ObservedObject var themeObserver = ThemeState.shared
    func body(content: Content) -> some View {
        content.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
    }
}
