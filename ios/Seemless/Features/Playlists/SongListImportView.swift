import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// A playlist file from another app (CSV, M3U, XSPF, JSON): which of its songs are in this library, a playlist
/// made of them, and a look for downloads of the others. Nothing changes until a button is tapped.
struct SongListImportView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var list: SongList?
    @State private var problem: String?
    @State private var name = ""
    @State private var done: String?
    @State private var download: DownloadRequest?
    @State private var matches: [UUID?] = []

    static let types: [UTType] = SongList.fileExtensions.compactMap { UTType(filenameExtension: $0) }
    static func reads(_ u: URL) -> Bool { SongList.fileExtensions.contains(u.pathExtension.lowercased()) }

    var body: some View {
        NavigationStack {
            Group {
                if let problem { ContentUnavailableNote(title: "Cannot Import", text: problem) }
                else if let list { page(list) }
                else { ProgressView("Reading the file…") }
            }
            .navigationTitle("Import Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(done == nil ? "Cancel" : "Done") { dismiss() } } }
        }
        .task { await read() }
        // songs that were downloaded meanwhile count as found
        .onChange(of: library.tracks.count) { _ in if let list { Task { await match(list) } } }
        .sheet(item: $download) { DownloadSheet(request: $0) }
    }

    /// The playlist these songs would join: one with the same name takes them in, so a list can be imported again.
    private var existing: Playlist? {
        let n = TextKey.fold(name)
        return n.isEmpty ? nil : library.playlists.first { TextKey.fold($0.name) == n }
    }

    private func page(_ l: SongList) -> some View {
        let found = matches.compactMap { $0 }, missing = zip(l.rows, matches).filter { $0.1 == nil }.map { $0.0 }
        return ThemedList(grouped: true) {
            Section {
                TextField("Name", text: $name).accessibilityIdentifier("songList.name")
                Button { save(found) } label: { Label(existing == nil ? "Create Playlist" : "Add to “\(existing?.name ?? "")”", systemImage: "music.note.list") }
                    .disabled(found.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("songList.create")
                if let done { Text(done).font(.footnote).foregroundStyle(Theme.secondaryText) }
            } header: { Text("\(l.rows.count) songs · \(found.count) in your library") } footer: {
                if l.skipped > 0 { Text("\(l.skipped) entries were left out: they have no title or artist, or the list is too long.") }
            }
            if !missing.isEmpty {
                Section {
                    if library.settings.onlineDiscovery {
                        Button { download = DownloadRequest(list: missing.map(\.item), named: name) } label: { Label("Look for Downloads…", systemImage: "arrow.down.circle") }
                            .accessibilityIdentifier("songList.download")
                    }
                    ForEach(Array(missing.enumerated()), id: \.offset) { _, r in row(r) }
                } header: { Text("Not in Your Library · \(missing.count)") } footer: {
                    Text("A song list holds names, not music. When more of these songs are in your library, import the file again to add them.")
                }
            }
        }
    }

    private func row(_ r: SongList.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(r.title).lineLimit(1)
            Text([r.artist, r.album].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func save(_ ids: [UUID]) {
        let new: Int, title: String
        if let p = existing { new = library.addNewToPlaylist(p.id, ids).count; title = p.name }
        else { let p = library.createPlaylist(name, trackIds: PlaylistAdding.newTracks(ids, existing: [])); new = p.trackIds.count; title = p.name }
        done = new == 0 ? "“\(title)” has all of these songs already." : "\(new) song\(new == 1 ? "" : "s") added to “\(title)”."
    }

    private func read() async {
        guard list == nil, problem == nil else { return }
        let u = url
        let r = await Task.detached(priority: .userInitiated) { () -> Result<SongList, Error> in
            let open = u.startAccessingSecurityScopedResource()
            defer { if open { u.stopAccessingSecurityScopedResource() } }
            return Result {
                // a huge file is refused before it is loaded
                if let n = try u.resourceValues(forKeys: [.fileSizeKey]).fileSize, n > SongList.maxBytes { throw SongList.Problem.tooLarge }
                return try SongList.read(Data(contentsOf: u), fileName: u.lastPathComponent)
            }
        }.value
        switch r {
        case .success(let l): await match(l); name = l.name; list = l
        case .failure(let e): problem = e.localizedDescription
        }
    }

    private func match(_ l: SongList) async {
        let tracks = library.tracks
        matches = await Task.detached(priority: .userInitiated) { l.matches(in: tracks) }.value
    }
}
