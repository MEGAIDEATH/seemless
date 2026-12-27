import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

enum PlaylistPackageType {
    /// Declared in the app's Info.plist (exported type, conforms to public.zip-archive).
    static let type = UTType(exportedAs: "io.github.megaideath.seemless.playlist", conformingTo: .zip)
}

/// Share a playlist with another iPhone: information only, or with the audio files. Shows the size before
/// exporting, warns when it is large, can be cancelled, then opens the share sheet (AirDrop, Files…).
struct PlaylistShareSheet: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let playlistId: UUID
    @State private var withAudio = false
    @State private var progress: Double?
    @State private var flag: CancellationFlag?
    @State private var shared: ShareItem?
    @State private var failure: String?

    static let largeBytes: Int64 = 500_000_000

    var body: some View {
        NavigationStack {
            if let p = library.playlists.first(where: { $0.id == playlistId }) { content(p) }
            else { Text("This playlist no longer exists.").foregroundStyle(Theme.secondaryText) }
        }
        .sheet(item: $shared, onDismiss: { dismiss() }) { ShareSheet(items: [$0.url]) }
        .interactiveDismissDisabled(progress != nil)
    }

    private func content(_ p: Playlist) -> some View {
        let sources = library.shareSources(p)
        let size = PlaylistPackage.estimatedSize(sources, includeAudio: withAudio)
        return ThemedList(grouped: true) {
            Section {
                option(title: "Playlist Information", detail: "Names, order, tags and artwork. The other iPhone finds the songs in its own library and lists any it does not have.",
                       symbol: "list.bullet.rectangle", selected: !withAudio) { withAudio = false }
                    .accessibilityIdentifier("share.infoOnly")
                option(title: "Playlist with Audio Files", detail: "Also copies the \(sources.count) song files, so the other iPhone can add the ones it is missing.",
                       symbol: "waveform", selected: withAudio) { withAudio = true }
                    .accessibilityIdentifier("share.withAudio")
            } header: { Text("\(p.name) · \(sources.count) song\(sources.count == 1 ? "" : "s")") }
            Section {
                LabeledContent("Estimated size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .accessibilityIdentifier("share.size")
                if withAudio && size >= Self.largeBytes {
                    Label("This is a large package. Make sure both iPhones have enough free space; AirDrop works best for it.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
            Section {
                if let progress {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: progress)
                        Text("Preparing… \(Int(progress * 100)) %").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    Button("Cancel", role: .destructive) { flag?.cancel() }
                } else {
                    Button { export(p) } label: { Label("Export and Share", systemImage: "square.and.arrow.up") }
                        .disabled(sources.isEmpty)
                        .accessibilityIdentifier("share.export")
                }
            }
        }
        .navigationTitle("Share Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { flag?.cancel(); dismiss() }.disabled(progress != nil) } }
    }

    private func option(title: String, detail: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func export(_ p: Playlist) {
        failure = nil
        let f = CancellationFlag()
        flag = f; progress = 0
        library.exportPlaylist(p, includeAudio: withAudio, flag: f, progress: { progress = $0 }) { r in
            progress = nil; flag = nil
            switch r {
            case .success(let url): shared = ShareItem(url: url)
            case .failure(let e): if !(e is PlaylistPackage.Cancelled) { failure = "The playlist could not be exported: \(e.localizedDescription)" }
            }
        }
    }
}

/// Import a playlist package: what was found here, what is missing, and (in packages with audio) adding
/// the missing songs from the package. Nothing changes until Import is tapped.
struct PlaylistImportSheet: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let url: URL
    @State private var plan: PlaylistImportPlan?
    @State private var problem: String?
    @State private var addIncluded = true
    @State private var working = false
    @State private var created: Playlist?
    @State private var stillMissing: [PlaylistPackage.Match] = []
    @State private var choosingFiles = false

    var body: some View {
        NavigationStack {
            Group {
                if let problem { ContentUnavailableNote(title: "Cannot Import", text: problem) }
                else if let plan { content(plan) }
                else { ProgressView("Reading the playlist…") }
            }
            .navigationTitle(created == nil ? "Import Playlist" : "Playlist Imported")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(created == nil ? "Cancel" : "Done") { dismiss() }.disabled(working) }
                if created == nil, let plan {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import") { run(plan) }.disabled(working).accessibilityIdentifier("import.confirm")
                    }
                }
            }
        }
        .interactiveDismissDisabled(working)
        .task { library.inspectPlaylistPackage(url) { r in switch r { case .success(let p): plan = p; case .failure(let e): problem = e.localizedDescription } } }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r, let plan, let p = created else { return }
            library.importFiles(urls) { _ in stillMissing = library.rematch(plan, into: p.id) }
        }
    }

    private func content(_ plan: PlaylistImportPlan) -> some View {
        let found = plan.matches.count - plan.missing.count
        let missing = created == nil ? plan.missing : stillMissing
        return ThemedList(grouped: true) {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.manifest.playlist.name).font(.title3.weight(.bold))
                    Text("\(plan.matches.count) songs · \(found) in your library · \(plan.missing.count) missing").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    Text(plan.manifest.includesAudio ? "This package includes audio files." : "This package holds playlist information only, no audio.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                if created == nil, !plan.missingWithAudio.isEmpty {
                    Toggle("Add the \(plan.missingWithAudio.count) missing song\(plan.missingWithAudio.count == 1 ? "" : "s") from the package", isOn: $addIncluded)
                        .accessibilityIdentifier("import.addIncluded")
                    Text("They are added as new files. Nothing in your library is replaced or deleted.").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                if working { ProgressView("Importing…") }
                if let p = created { Label("“\(p.name)” was added to your playlists.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
            }
            if !missing.isEmpty {
                Section {
                    ForEach(missing, id: \.entry.position) { m in missingRow(m) }
                    if created != nil {
                        Button { choosingFiles = true } label: { Label("Import Music for Missing Songs…", systemImage: "folder.badge.plus") }
                    }
                } header: { Text(created == nil ? "Not in Your Library" : "Still Missing") } footer: {
                    Text(created == nil ? "These songs are not on this iPhone. They are left out of the playlist until their music is added." : "Add their music from Files and they are put in the playlist in order.")
                }
            }
            Section("Songs") {
                ForEach(plan.matches, id: \.entry.position) { m in
                    HStack(spacing: 10) {
                        Text("\(m.entry.position)").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(minWidth: 24, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.entry.title).lineLimit(1)
                            Text(m.entry.artist ?? "").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: m.found ? "checkmark.circle.fill" : "questionmark.circle").foregroundStyle(m.found ? Theme.accent : .orange)
                            .accessibilityLabel(m.found ? "In your library" : "Missing")
                    }
                }
            }
        }
    }

    private func missingRow(_ m: PlaylistPackage.Match) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(m.entry.title).lineLimit(1)
                Text([m.entry.artist, m.entry.album].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let u = m.entry.appleMusicURL.flatMap(URL.init(string:)) {
                Button { openURL(u) } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Find \(m.entry.title) in Apple Music")
            }
        }
    }

    private func run(_ plan: PlaylistImportPlan) {
        working = true
        library.importPlaylist(plan, addIncluded: addIncluded) { p, missing in
            working = false; created = p; stillMissing = missing
        }
    }
}
