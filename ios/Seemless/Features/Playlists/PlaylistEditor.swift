import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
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
    @State private var photo: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var choosingPhoto = false
    @State private var message: String?

    enum Choice { case keep, automatic, picture(UIImage, Data) }

    var body: some View {
        NavigationStack {
            if let p = library.playlists.first(where: { $0.id == playlistId }) { form(p) } else { Text("This playlist was deleted.").foregroundStyle(Theme.secondaryText) }
        }
    }

    private func form(_ p: Playlist) -> some View {
        ThemedForm {
            Section {
                HStack { Spacer(); preview(p); Spacer() }.listRowBackground(Color.clear)
                PhotosPicker(selection: $photo, matching: .images) { Label("Choose from Photos", systemImage: "photo") }
                    .accessibilityIdentifier("playlistEditor.photos")
                Button { choosingFile = true } label: { Label("Choose from Files", systemImage: "folder") }
                    .accessibilityIdentifier("playlistEditor.files")
                if hasPicture(p) {
                    Button(role: .destructive) { choice = .automatic; photo = nil } label: { Label("Remove Picture", systemImage: "trash") }
                        .accessibilityIdentifier("playlistEditor.remove")
                }
            } header: { Text("Artwork") } footer: {
                Text(hasPicture(p) ? "Seemless keeps its own copy. Your original picture is not changed." : "Made from the covers of its songs.")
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
        .confirmationDialog("Change Artwork", isPresented: $choosingPicture, titleVisibility: .visible) {
            Button("Choose from Photos") { choosingPhoto = true }
            Button("Choose from Files") { choosingFile = true }
            if hasPicture(p) { Button("Remove Picture", role: .destructive) { choice = .automatic; photo = nil } }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { item in
            guard let item else { return }
            Task { @MainActor in
                if let d = try? await item.loadTransferable(type: Data.self) { use(d) } else { message = "The picture could not be read." }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { r in
            guard case .success(let url) = r else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url) { use(d) } else { message = "The picture could not be read." }
        }
        .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
    }

    private func hasPicture(_ p: Playlist) -> Bool {
        switch choice { case .keep: return p.artworkId != nil; case .automatic: return false; case .picture: return true }
    }

    @ViewBuilder private func preview(_ p: Playlist) -> some View {
        switch choice {
        case .picture(let img, _):
            Image(uiImage: img).resizable().scaledToFill().frame(width: 200, height: 200).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel("Preview of the new artwork").accessibilityIdentifier("playlistEditor.preview")
        case .automatic: PlaylistArtwork(playlist: { var q = p; q.artworkId = nil; return q }(), size: 200, corner: 14)
        case .keep: PlaylistArtwork(playlist: p, size: 200, corner: 14)
        }
    }

    private func use(_ data: Data) {
        guard let (img, jpg) = PlaylistPicture.make(data) else { message = "This file is not a picture Seemless can read."; return }
        choice = .picture(img, jpg)
    }

    private func save(_ p: Playlist) {
        do {
            switch choice {
            case .keep: break
            case .automatic: try library.setPlaylistArtwork(p.id, nil)
            case .picture(_, let data): try library.setPlaylistArtwork(p.id, data)
            }
            library.editPlaylist(p.id, name: name, details: details)
            dismiss()
        } catch { message = "The picture could not be saved: \(error.localizedDescription)" }
    }
}

enum PlaylistPicture {
    /// A square copy of at most 1200 pixels, cut from the middle.
    static func make(_ data: Data) -> (UIImage, Data)? {
        guard let src = UIImage(data: data), src.size.width > 0, src.size.height > 0 else { return nil }
        let w = src.size.width * src.scale, h = src.size.height * src.scale
        let side = min(min(w, h), 1200), k = side / min(w, h)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: side, height: side))
            src.draw(in: CGRect(x: (side - w * k) / 2, y: (side - h * k) / 2, width: w * k, height: h * k))
        }
        return img.jpegData(compressionQuality: 0.88).map { (img, $0) }
    }
}
