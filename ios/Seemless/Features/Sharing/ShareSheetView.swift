import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

enum SharePackageType {
    /// Declared in the app's Info.plist (exported types, conform to public.zip-archive).
    static let package = UTType(exportedAs: "io.github.megaideath.seemless.package", conformingTo: .zip)
    /// Playlist files from Seemless 1.2.x.
    static let playlist = UTType(exportedAs: "io.github.megaideath.seemless.playlist", conformingTo: .zip)
    static let all: [UTType] = [package, playlist, .zip]
    static func isShare(_ url: URL) -> Bool { [SharePackage.fileExtension, SharePackage.playlistFileExtension].contains(url.pathExtension.lowercased()) }
}

/// Sharing anything: as a picture to show, or as a Seemless file the other iPhone can import, without or with
/// the music. Shows the size before exporting, warns when it is large, can be cancelled, then opens the
/// system's share sheet (AirDrop, Messages, Files…).
struct ShareSheetView: View {
    enum Form { case picture, file, music }
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var collections: PersonalCollections
    @EnvironmentObject var info: ArtistInfoService
    @EnvironmentObject var pages: ArtistPageService
    @Environment(\.dismiss) private var dismiss
    let subject: ShareSubject
    @State private var content: ShareContent?
    @State private var gone = false
    @State private var images: [String: UIImage] = [:]
    @State private var tint = Color(hex: 0xFA2D48)
    @State private var form = Form.file
    @State private var withPhoto = true
    @State private var progress: Double?
    @State private var flag: CancellationFlag?
    @State private var shared: ShareItem?
    @State private var failure: String?

    static let largeBytes: Int64 = 500_000_000

    var body: some View {
        NavigationStack {
            Group {
                if let content { page(content) }
                else if gone { ContentUnavailableNote(title: "Nothing to Share", text: "This is no longer in your library.") }
                else { ProgressView() }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { flag?.cancel(); dismiss() }.disabled(progress != nil) } }
        }
        .sheet(item: $shared) { ShareSheet(items: [$0.url]) }
        .interactiveDismissDisabled(progress != nil)
        .task { await prepare() }
    }

    /// Everything by one artist: the music itself is what is meant.
    private var isWholeArtist: Bool { if case .artistMusic = subject { return true }; return false }

    @MainActor private func prepare() async {
        guard content == nil else { return }
        guard var c = library.shareContent(subject, collections: collections, profile: { info.profile($0) }) else { gone = true; return }
        form = c.kind == .recap || c.kind == .statistics ? .picture : isWholeArtist ? .music : .file
        content = c
        if case .artist(let a) = subject {
            // the picture shown on the artist's page, if it is on this iPhone or may be fetched
            if let u = pages.pictureURL(a.key, pixels: 1200), let i = await RemoteImages.shared.image(u, maxPixel: 1000) { c.cover = photoFile(i) }
            else if let u = c.manifest.artist?.profile.summary?.imageURL, c.manifest.artist?.profile.uncertain != true,
                    let i = await ArtistImageStore.shared.image(u, allowDownload: library.settings.onlineMetadata) { c.cover = photoFile(i) }
            content = c
        }
        let store = library.artworkStore
        let cover = c.cover ?? c.coverTrackId.map { store.url($0) }
        images = await ShareCard.load(cover: cover, pictures: c.pictures)
        if let id = c.coverTrackId, let ui = await Task.detached(operation: { store.accent(id) }).value { tint = Color(ui) }
    }
    private func photoFile(_ i: UIImage) -> URL? {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("share-artist-photo.jpg")
        guard let d = i.jpegData(compressionQuality: 0.9), (try? d.write(to: u, options: .atomic)) != nil else { return nil }
        return u
    }

    private func page(_ c: ShareContent) -> some View {
        let songs = c.sources.count, playable = c.sources.filter { $0.audio != nil }.count
        let size = SharePackage.estimatedSize(c.sources, includeAudio: form == .music)
        return ThemedList(grouped: true) {
            Section {
                ShareCardPreview(card: ShareCard(manifest: preview(c), images: images, tint: tint))
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("share.card")
            }
            Section {
                option(.picture, title: "Picture", detail: "An image of this card, for Messages, Photos or social apps.", symbol: "photo", id: "share.picture")
                option(.file, title: "Seemless File", detail: fileText(c), symbol: "doc", id: "share.infoOnly")
                if c.kind.holdsSongs, playable > 0 {
                    option(.music, title: "Seemless File with Music", detail: playable < songs ? "Also copies the \(playable) song files that are on this iPhone." : "Also copies \(songs == 1 ? "the song file" : "the \(songs) song files"), so the other iPhone can add what it is missing.",
                           symbol: "waveform", id: "share.withAudio")
                }
            }
            if form != .picture {
                Section {
                    if c.kind == .artist, c.cover != nil {
                        Toggle("Include the Artist's Picture", isOn: $withPhoto).accessibilityIdentifier("share.photo")
                    }
                    LabeledContent("Estimated size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).accessibilityIdentifier("share.size")
                    if form == .music && size >= Self.largeBytes {
                        Label("This is a large package. Make sure both iPhones have enough free space; AirDrop works best for it.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
            Section {
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
                if let progress {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: progress)
                        Text("Preparing… \(Int(progress * 100)) %").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    Button("Cancel", role: .destructive) { flag?.cancel() }
                } else {
                    Button { export(c) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        .disabled(c.kind.holdsSongs && c.kind != .replay && c.sources.isEmpty)
                        .accessibilityIdentifier("share.export")
                }
            }
        }
        .navigationTitle(isWholeArtist ? "Share All Music" : "Share \(c.kind.label)")
    }

    /// The card shows the songs' number and length, which the package gets only when it is written.
    private func preview(_ c: ShareContent) -> SharePackage.Manifest {
        var m = c.manifest
        if m.tracks.isEmpty, m.figures == nil { m.tracks = c.sources.enumerated().map { .init($1.track, position: $0 + 1) } }
        return m
    }

    private func fileText(_ c: ShareContent) -> String {
        switch c.kind {
        case .artist: return "Name, biography, genres, links and releases, to open in Seemless on another iPhone. It holds no music."
        case .recap, .statistics: return "The figures, to look at in Seemless on another iPhone. They are never added to its own statistics."
        default: return "Names, order, tags and artwork, but no music: the other iPhone finds the songs in its own library and lists any it does not have."
        }
    }

    private func option(_ f: Form, title: String, detail: String, symbol: String, id: String) -> some View {
        Button { form = f } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 4)
                Image(systemName: form == f ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(form == f ? Theme.accent : Theme.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(form == f ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    @MainActor private func export(_ c: ShareContent) {
        failure = nil
        if form == .picture {
            do {
                guard let i = ShareCard.render(preview(c), images: images, tint: tint) else { throw CocoaError(.fileWriteUnknown) }
                shared = ShareItem(url: try library.sharePicture(i, title: c.manifest.title))
            } catch { failure = "The picture could not be made: \(error.localizedDescription)" }
            return
        }
        var c = c
        if c.kind == .artist, !withPhoto { c.cover = nil }
        let f = CancellationFlag()
        flag = f; progress = 0
        library.exportShare(c, includeAudio: form == .music, flag: f, progress: { progress = $0 }) { r in
            progress = nil; flag = nil
            switch r {
            case .success(let url): shared = ShareItem(url: url)
            case .failure(let e): if !(e is SharePackage.Cancelled) { failure = "This could not be exported: \(e.localizedDescription)" }
            }
        }
    }
}
