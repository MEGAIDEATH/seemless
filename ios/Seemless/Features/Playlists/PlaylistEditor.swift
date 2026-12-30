import SwiftUI
import SeemlessCore

/// Edit Playlist: its picture, name and description. Nothing changes until Save.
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
        }
        .navigationTitle("Edit Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save(p) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("playlistEditor.save") }
        }
        .onAppear {
            name = p.name; details = p.details ?? ""
            // the sheet has to be there before it can take the keyboard or show a choice
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if start == .artwork { choosingPicture = true } else if start != .all { field = start } }
        }
        .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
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
            dismiss()
        } catch { message = "The picture could not be saved: \(error.localizedDescription)" }
    }
}
