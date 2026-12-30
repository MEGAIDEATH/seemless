import SwiftUI
import SeemlessCore

/// Edit Playlist: its picture, name, description and songs on one page. Nothing changes until Save.
struct PlaylistEditor: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let playlistId: UUID
    var start = LibraryModel.PlaylistEditFocus.all
    @State private var choosingPicture = false
    @FocusState private var field: LibraryModel.PlaylistEditFocus?
    @State private var name = ""
    @State private var details = ""
    @State private var choice = Choice.keep
    @State private var message: String?
    /// The same song may be in a playlist twice, so every place has its own mark.
    private struct Place: Identifiable { let id = UUID(); let track: UUID }
    @State private var places: [Place] = []
    @State private var before: [UUID] = []
    @State private var adding = false

    enum Choice { case keep, automatic, picture(PickedArtwork) }

    var body: some View {
        NavigationStack {
            if let p = library.playlists.first(where: { $0.id == playlistId }) { form(p) } else { Text("This playlist was deleted.").foregroundStyle(Theme.secondaryText) }
        }
    }

    private func form(_ p: Playlist) -> some View {
        ThemedForm {
            Section {
                HStack { Spacer(); preview(p); Spacer() }.listRowBackground(Color.clear)
                ArtworkPickButtons(id: "playlistEditor", asks: $choosingPicture) { choice = .picture($0) }
                if hasPicture(p) {
                    Button(role: .destructive) { choice = .automatic } label: { Label("Remove Picture", systemImage: "trash") }
                        .accessibilityIdentifier("playlistEditor.remove")
                }
            } header: { Text("Artwork") } footer: {
                Text(pictureNote(p))
            }
            Section("Name") { TextField("Name", text: $name).focused($field, equals: .name).accessibilityIdentifier("playlistEditor.name") }
            Section("Description") { TextField("A few words about this playlist", text: $details, axis: .vertical).lineLimit(2...6).focused($field, equals: .details).accessibilityIdentifier("playlistEditor.details") }
            Section {
                Button { adding = true } label: { Label("Add Songs", systemImage: "plus") }
                    .accessibilityIdentifier("playlistEditor.addSongs")
                ForEach(places) { place in if let t = library.track(place.track) { row(t) } }
                    .onDelete { places.remove(atOffsets: $0) }
                    .onMove { places.move(fromOffsets: $0, toOffset: $1) }
            } header: { Text("Songs") } footer: {
                if !places.isEmpty { Text("\(length). Drag a song by its handle to move it.") }
            }
        }
        // the handles and the red buttons are there at once; the other rows keep their own buttons
        .environment(\.editMode, .constant(.active))
        .buttonStyle(.borderless)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $adding) {
            SongPicker { ids in places += PlaylistAdding.newTracks(ids, existing: places.map(\.track)).map { Place(track: $0) } }.environmentObject(library)
        }
        .navigationTitle("Edit Playlist")
        .interactiveDismissDisabled(changed(p))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save(p) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("playlistEditor.save") }
        }
        .onAppear {
            name = p.name; details = p.details ?? ""
            before = p.trackIds.filter { library.track($0) != nil }; places = before.map { Place(track: $0) }
            // the sheet has to be there before it can take the keyboard or show a choice
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if start == .artwork { choosingPicture = true } else if start != .all { field = start } }
        }
        .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
    }

    private func changed(_ p: Playlist) -> Bool {
        if case .keep = choice { return name != p.name || details != (p.details ?? "") || places.map(\.track) != before }
        return true
    }

    private var length: String {
        let l = places.compactMap { library.track($0.track) }
        return AlbumFacts.length(count: l.count, durationMs: l.reduce(0) { $0 + $1.durationMs })
    }

    private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: t.id, size: 44, corner: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).lineLimit(1)
                Text(t.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("playlistEditor.song.\(t.title)")
    }

    private func hasPicture(_ p: Playlist) -> Bool {
        switch choice { case .keep: return p.artworkId != nil; case .automatic: return false; case .picture: return true }
    }

    @ViewBuilder private func preview(_ p: Playlist) -> some View {
        switch choice {
        case .picture(let a):
            Image(uiImage: a.preview).resizable().scaledToFill().frame(width: 200, height: 200).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel("Preview of the new artwork").accessibilityIdentifier("playlistEditor.preview")
        case .automatic: PlaylistArtwork(playlist: { var q = p; q.artworkId = nil; return q }(), size: 200, corner: 14)
        case .keep: PlaylistArtwork(playlist: p, size: 200, corner: 14)
        }
    }

    private func pictureNote(_ p: Playlist) -> String {
        if hasPicture(p) { return "Seemless keeps its own copy. Your original is not changed." }
        let now: String = p.mix == nil ? "Made from the covers of its songs." : "The mix’s own cover."
        return now + " A picture, a GIF or a video of up to 30 seconds can take its place."
    }

    private func save(_ p: Playlist) {
        do {
            switch choice {
            case .keep: break
            case .automatic: try library.setPlaylistArtwork(p.id, nil); OwnArtwork.shared.remove(.playlist(p.id))
            case .picture(let a):
                try library.setPlaylistArtwork(p.id, a.square)
                try OwnArtwork.shared.keep(.playlist(p.id), a)
            }
            library.editPlaylist(p.id, name: name, details: details)
            let songs = places.map(\.track)
            // songs that came in while this page was open stay
            if songs != before { library.setPlaylistSongs(p.id, songs, instead: before) }
            dismiss()
        } catch { message = "The picture could not be saved: \(error.localizedDescription)" }
    }
}
