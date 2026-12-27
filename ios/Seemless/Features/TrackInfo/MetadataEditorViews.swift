import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import SeemlessCore

/// Edit a song's information: title, artist, album, album artist, genre, year, track and disc number,
/// composer, lyrics and artwork (from Files or Photos). The screen says beforehand whether the change
/// goes into the file or stays in Seemless's library, and afterwards which one actually happened.
struct TagEditorView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    let trackId: UUID
    @State private var tags: TagSnapshot?
    @State private var year = ""
    @State private var trackNo = ""
    @State private var discNo = ""
    @State private var originalDate = ""
    @State private var listedUnder = ""
    @State private var lyrics = ""
    @State private var originalLyrics = ""
    @State private var artwork: Data?
    @State private var photo: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var message: String?
    @State private var dismissAfterMessage = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ThemedForm {
                if let t = library.track(trackId), tags != nil {
                    Section {
                        HStack(spacing: 14) {
                            artworkPreview(t)
                            VStack(alignment: .leading, spacing: 8) {
                                PhotosPicker(selection: $photo, matching: .images) { Label("Choose from Photos", systemImage: "photo") }
                                Button { pickingFile = true } label: { Label("Choose from Files", systemImage: "folder") }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless) // two buttons in one form row: each must act alone
                        }
                    } header: { Text("Artwork") }
                    Section("Song") {
                        field("Title", Binding(get: { tags!.title }, set: { tags!.title = $0 }))
                        optional("Artist", \.artist)
                        optional("Composer", \.composer)
                        HStack {
                            numberField("Track", $trackNo)
                            Divider()
                            numberField("Disc", $discNo)
                        }
                    }
                    Section {
                        optional("Album", \.album)
                        optional("Album Artist", \.albumArtist)
                        LabeledContent("Listed Under") { TextField("Worked out from the credit", text: $listedUnder).multilineTextAlignment(.trailing) }
                            .accessibilityHint("The artist this song's album is listed under when the credit names several artists")
                        optional("Genre", \.genre)
                        numberField("Year", $year)
                        LabeledContent("Original Release") { TextField("1973 or 1973-03-01", text: $originalDate).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing) }
                            .accessibilityIdentifier("tagEditor.originalDate")
                    } header: { Text("Album") } footer: { Text("Separate several genres with “;”. Year is this edition’s; Original Release is when the song first came out, and is kept in Seemless’s library.") }
                    Section {
                        TextEditor(text: $lyrics).frame(minHeight: 120).font(.body)
                            .accessibilityLabel("Lyrics")
                    } header: { Text("Lyrics") } footer: { Text("Plain text, or LRC with [mm:ss.xx] timestamps for synced lyrics. Lyrics are kept in Seemless's library; the file is not changed for them.") }
                    Section {
                        Label(writeNote(t), systemImage: library.fileWriteBlocker(t) == nil ? "doc.badge.gearshape" : "internaldrive")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                        if !t.libraryOnlyFields.isEmpty {
                            Text("Already edited in the library only: \(t.libraryOnlyFields.map(Self.fieldName).joined(separator: ", ")).")
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                        if t.originalTags != nil {
                            Button("Revert to Original Tags", role: .destructive) {
                                do { _ = try library.revertTags(trackId); load(); message = "Reverted to the tags the song was imported with." } catch { message = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit Song Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(saving || (tags?.title.trimmingCharacters(in: .whitespaces).isEmpty ?? true))
                        .accessibilityIdentifier("tagEditor.save")
                }
            }
            .onAppear { if tags == nil { load() } }
            .onChange(of: photo) { item in
                guard let item else { return }
                Task { if let d = try? await item.loadTransferable(type: Data.self) { setArtwork(d) } }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { r in
                guard case .success(let url) = r else { return }
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url) { setArtwork(d) } else { message = "The image could not be read." }
            }
            .alert("Song Info", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; if dismissAfterMessage { dismiss() } } })) {
                Button("OK") {}
            } message: { Text(message ?? "") }
        }
    }

    static func fieldName(_ raw: String) -> String {
        switch raw {
        case "albumArtist": return "album artist"; case "track": return "track number"; case "disc": return "disc number"
        default: return raw
        }
    }

    private func writeNote(_ t: Track) -> String {
        library.fileWriteBlocker(t) ?? "Changes are written into Seemless's copy of the \(t.format) file; it is checked to carry identical audio before it replaces the old one."
    }

    @ViewBuilder private func artworkPreview(_ t: Track) -> some View {
        if let artwork, let img = UIImage(data: artwork) {
            Image(uiImage: img).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("New artwork")
        } else {
            ArtworkImage(trackId: t.id, size: 96, corner: 8)
        }
    }

    private func setArtwork(_ d: Data) {
        guard let img = UIImage(data: d) else { message = "That file is not an image Seemless can use."; return }
        // stored at up to 1400 px as JPEG (what tag readers expect), never larger than the original
        artwork = ArtworkNormalizer.jpeg(img, maxPixel: 1400) ?? d
    }

    private func field(_ label: String, _ b: Binding<String>) -> some View {
        LabeledContent(label) { TextField(label, text: b).multilineTextAlignment(.trailing) }
    }
    private func optional(_ label: String, _ kp: WritableKeyPath<TagSnapshot, String?>) -> some View {
        field(label, Binding(get: { tags?[keyPath: kp] ?? "" }, set: { tags?[keyPath: kp] = $0.isEmpty ? nil : $0 }))
    }
    private func numberField(_ label: String, _ b: Binding<String>) -> some View {
        LabeledContent(label) { TextField(label, text: b).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
    }

    private func load() {
        guard let t = library.track(trackId) else { return }
        tags = t.tagSnapshot
        year = t.year.map(String.init) ?? ""; trackNo = t.trackNumber.map(String.init) ?? ""; discNo = t.discNumber.map(String.init) ?? ""
        originalDate = t.dates.original ?? ""
        listedUnder = t.primaryArtist ?? ""
        lyrics = t.userLyrics ?? t.lyrics ?? ""; originalLyrics = lyrics
        artwork = nil
    }

    private func save() {
        guard var new = tags else { return }
        new.year = Int(year); new.trackNumber = Int(trackNo); new.discNumber = Int(discNo)
        new.title = new.title.trimmingCharacters(in: .whitespaces)
        saving = true
        defer { saving = false }
        do {
            let lyricsEdit: String?? = lyrics == originalLyrics ? nil : .some(lyrics)
            let date = originalDate.trimmingCharacters(in: .whitespaces), dateChanged = date != (library.track(trackId)?.dates.original ?? "")
            if dateChanged, !date.isEmpty, SongDates.normalize(date) == nil { message = "Write the original release as 1973, 1973-03 or 1973-03-01."; return }
            if dateChanged { library.update(trackId) { $0.setOriginalDate(date) } }
            let primary = listedUnder.trimmingCharacters(in: .whitespaces)
            if (library.track(trackId)?.primaryArtist ?? "") != primary { library.update(trackId) { $0.primaryArtist = primary.isEmpty ? nil : primary } }
            switch try library.editTags(trackId, to: new, artwork: artwork.map(LibraryModel.ArtworkEdit.init), lyrics: lyricsEdit) {
            case .writtenToFile: message = "Saved into the file."
            case .savedInLibraryOnly(let reason): message = "Saved in Seemless's library only. " + reason
            case .nothingChanged: dismiss(); return
            }
            dismissAfterMessage = true
            player.refreshNowPlayingInfo()
            player.applyLoop()
        } catch { message = "The changes could not be saved: \(error.localizedDescription). Nothing was changed." }
    }
}

/// Edit the information every song of an album shares. Only the fields you change are applied.
struct AlbumEditorView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    let albumId: AlbumID
    @State private var title = ""
    @State private var artist = ""
    @State private var genre = ""
    @State private var year = ""
    @State private var listedUnder = ""
    @State private var initialListed = ""
    @State private var initial: (String, String, String, String) = ("", "", "", "")
    @State private var artwork: Data?
    @State private var photo: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ThemedForm {
                if let a = library.index.albums[albumId] {
                    Section("Artwork") {
                        HStack(spacing: 14) {
                            if let artwork, let img = UIImage(data: artwork) {
                                Image(uiImage: img).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 8))
                            } else { ArtworkImage(trackId: a.artworkTrackId, size: 96, corner: 8) }
                            VStack(alignment: .leading, spacing: 8) {
                                PhotosPicker(selection: $photo, matching: .images) { Label("Choose from Photos", systemImage: "photo") }
                                Button { pickingFile = true } label: { Label("Choose from Files", systemImage: "folder") }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless) // two buttons in one form row: each must act alone
                        }
                    }
                    Section {
                        LabeledContent("Album") { TextField("Album", text: $title).multilineTextAlignment(.trailing) }
                        LabeledContent("Album Artist") { TextField("Album Artist", text: $artist).multilineTextAlignment(.trailing) }
                        LabeledContent("Listed Under") { TextField("Worked out from the credit", text: $listedUnder).multilineTextAlignment(.trailing) }
                        LabeledContent("Genre") { TextField("Genre", text: $genre).multilineTextAlignment(.trailing) }
                        LabeledContent("Year") { TextField("Year", text: $year).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    } footer: {
                        Text("Applies to all \(a.trackCount) songs of the album. FLAC and MP3 files in Seemless's storage are rewritten (audio checked to be identical); other songs keep the change in Seemless's library.")
                    }
                }
            }
            .navigationTitle("Edit Album Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .onAppear(perform: load)
            .onChange(of: photo) { item in
                guard let item else { return }
                Task { if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { artwork = ArtworkNormalizer.jpeg(img, maxPixel: 1400) ?? d } }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { r in
                guard case .success(let url) = r else { return }
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url), let img = UIImage(data: d) { artwork = ArtworkNormalizer.jpeg(img, maxPixel: 1400) ?? d }
                else { message = "That file is not an image Seemless can use." }
            }
            .alert("Album Info", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; dismiss() } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }

    private func load() {
        guard let a = library.index.albums[albumId], title.isEmpty else { return }
        let first = library.index.tracks(a.trackIds).first
        title = a.isUnknownAlbum ? "" : a.title
        artist = first?.albumArtist ?? ""
        genre = a.genre ?? ""
        year = (a.editionYear ?? a.year).map(String.init) ?? ""
        initial = (title, artist, genre, year)
        listedUnder = first?.primaryArtist ?? ""; initialListed = listedUnder
    }

    private func save() {
        func opt(_ s: String) -> String? { let t = s.trimmingCharacters(in: .whitespaces); return t.isEmpty ? nil : t }
        var c = LibraryModel.AlbumChanges()
        if title != initial.0 { c.album = .some(opt(title)) }
        if artist != initial.1 { c.albumArtist = .some(opt(artist)) }
        if genre != initial.2 { c.genre = .some(opt(genre)) }
        if year != initial.3 { c.year = .some(Int(year)) }
        let listed = listedUnder.trimmingCharacters(in: .whitespaces)
        if listed != initialListed, let a = library.index.albums[albumId] {
            for id in a.trackIds { library.update(id) { $0.primaryArtist = listed.isEmpty ? nil : listed } }
        }
        if c.isEmpty && artwork == nil { if listed != initialListed { message = "The album is now listed under \(listed.isEmpty ? "its credited artist" : listed) (kept in Seemless's library)." } else { dismiss() }; return }
        let r = library.editAlbum(albumId, changes: c, artwork: artwork.map(LibraryModel.ArtworkEdit.init))
        var parts: [String] = []
        if r.written > 0 { parts.append("\(r.written) song\(r.written == 1 ? "" : "s") saved into the file.") }
        if r.libraryOnly > 0 { parts.append("\(r.libraryOnly) song\(r.libraryOnly == 1 ? "" : "s") saved in Seemless's library only (their files cannot be rewritten).") }
        parts += r.failures
        player.refreshNowPlayingInfo()
        message = parts.isEmpty ? "Nothing changed." : parts.joined(separator: "\n")
    }
}

enum ArtworkNormalizer {
    /// Downscaled (never upscaled) JPEG of an image.
    static func jpeg(_ img: UIImage, maxPixel: CGFloat) -> Data? {
        let w = img.size.width * img.scale, h = img.size.height * img.scale
        let k = min(1, maxPixel / max(w, h))
        let size = CGSize(width: (w * k).rounded(), height: (h * k).rounded())
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
