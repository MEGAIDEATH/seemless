import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

struct LibraryView: View {
    enum Section: String, CaseIterable { case songs = "Songs", albums = "Albums", artists = "Artists" }
    enum Sort: String, CaseIterable { case title = "Title", artist = "Artist", album = "Album", added = "Recently Added", duration = "Duration" }

    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @State private var section: Section = .songs
    @State private var sort: Sort = .title
    @State private var query = ""
    @State private var importing = false
    @State private var pendingDelete: Track?

    static let importTypes: [UTType] = [.audio, UTType("org.xiph.flac"), UTType("org.xiph.ogg-audio"), UTType(filenameExtension: "ogg"),
                                        UTType(filenameExtension: "flac"), UTType(filenameExtension: "oga")].compactMap { $0 }

    var body: some View {
        NavigationStack {
            Group {
                if library.tracks.isEmpty { emptyState } else { content }
            }
            .navigationTitle("Library")
            .searchable(text: $query, prompt: "Songs, artists, albums")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if section == .songs {
                        Menu {
                            Picker("Sort by", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) } }
                        } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel("Sort songs")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { importing = true } label: { Label("Import Songs", systemImage: "square.and.arrow.down") }
                        Button { analysis.analyzeAll(library.tracks) } label: { Label("Find Loops in All Songs", systemImage: "wand.and.stars") }
                        if analysis.pendingCount > 0 {
                            Button(role: .destructive) { analysis.cancelAll() } label: { Label("Stop Finding Loops", systemImage: "stop") }
                        }
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Import and scan")
                    .disabled(library.importing)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): library.importFiles(urls)
                case .failure(let e): library.importMessages.append(e.localizedDescription)
                }
            }
            .overlay(alignment: .top) {
                if library.importing { ProgressView("Importing…").padding(10).background(.thinMaterial, in: Capsule()).padding(.top, 8) }
                else if analysis.pendingCount > 0 {
                    Label("Finding loops: \(analysis.pendingCount) song\(analysis.pendingCount == 1 ? "" : "s") left", systemImage: "wand.and.stars")
                        .font(.footnote).padding(8).background(.thinMaterial, in: Capsule()).padding(.top, 8)
                }
            }
            .alert("Import", isPresented: Binding(get: { !library.importMessages.isEmpty }, set: { if !$0 { library.importMessages.removeAll() } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.importMessages.joined(separator: "\n")) }
            .confirmationDialog("Remove “\(pendingDelete?.title ?? "")” from Seemless?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Remove Song", role: .destructive) {
                    if let t = pendingDelete {
                        if player.current?.id == t.id { player.stop() }
                        library.remove([t.id])
                    }
                    pendingDelete = nil
                }
            } message: { Text("Seemless deletes its own copy of the file. The original in Files is not touched. Saved loops are kept.") }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "infinity").font(.system(size: 54)).foregroundStyle(Theme.accent)
            Text("Your library is empty").font(.title3.weight(.semibold))
            Text("Import songs from Files. Seemless copies them into its own storage, so loops keep working even if the originals move.\nFLAC, WAV, AIFF, ALAC, AAC/M4A, MP3 and Ogg Vorbis are supported. Songs from Apple Music cannot be imported (they are protected).")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 32)
            Button { importing = true } label: { Label("Import Songs", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
        }
    }

    private var content: some View {
        List {
            if query.isEmpty {
                Picker("Show", selection: $section) { ForEach(Section.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                if section == .songs && !library.recentlyPlayed.isEmpty { recentlyPlayed }
            }
            switch query.isEmpty ? section : .songs {
            case .songs:
                let list = songs
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    Button { player.play(list, startAt: i) } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
                        .swipeActions { Button(role: .destructive) { pendingDelete = t } label: { Label("Remove", systemImage: "trash") } }
                        .contextMenu { trackMenu(t) }
                }
            case .albums:
                ForEach(albums) { album in
                    NavigationLink { TrackListView(title: album.name, tracks: album.tracks) } label: {
                        HStack(spacing: 12) {
                            ArtworkView(image: album.tracks.lazy.compactMap { library.artwork(for: $0) }.first, size: 56)
                            VStack(alignment: .leading) {
                                Text(album.name).lineLimit(1)
                                Text(album.artist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                            }
                        }
                    }
                }
            case .artists:
                ForEach(artists) { a in
                    NavigationLink { TrackListView(title: a.name, tracks: a.tracks) } label: {
                        HStack {
                            Text(a.name)
                            Spacer()
                            Text("\(a.tracks.count)").foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private var recentlyPlayed: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recently Played").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(library.recentlyPlayed) { t in
                        Button { player.play(library.recentlyPlayed, startAt: library.recentlyPlayed.firstIndex(of: t) ?? 0) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ArtworkView(image: library.artwork(for: t), size: 110, corner: 8)
                                Text(t.title).font(.caption).lineLimit(1).frame(width: 110, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private func trackMenu(_ t: Track) -> some View {
        Button { player.play([t], startAt: 0) } label: { Label("Play", systemImage: "play") }
        Button { analysis.analyze(t, force: true) } label: { Label("Find Loops Again", systemImage: "wand.and.stars") }
        Button(role: .destructive) { pendingDelete = t } label: { Label("Remove from Seemless", systemImage: "trash") }
    }

    // MARK: data

    private var filtered: [Track] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.lowercased().contains(q) || ($0.artist ?? "").lowercased().contains(q) || ($0.album ?? "").lowercased().contains(q)
        }
    }

    private var songs: [Track] {
        let l = filtered
        switch sort {
        case .title: return l.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: return l.sorted { ($0.displayArtist, $0.displayAlbum, $0.trackNumber ?? 0) < ($1.displayArtist, $1.displayAlbum, $1.trackNumber ?? 0) }
        case .album: return l.sorted { ($0.displayAlbum, $0.discNumber ?? 0, $0.trackNumber ?? 0) < ($1.displayAlbum, $1.discNumber ?? 0, $1.trackNumber ?? 0) }
        case .added: return l.sorted { $0.addedAt > $1.addedAt }
        case .duration: return l.sorted { $0.durationMs > $1.durationMs }
        }
    }

    struct TrackGroup: Identifiable {
        let name: String
        let artist: String
        let tracks: [Track]
        var id: String { name }
    }

    private var albums: [TrackGroup] {
        Dictionary(grouping: library.tracks) { $0.displayAlbum }
            .map { TrackGroup(name: $0.key, artist: $0.value.first?.albumArtist ?? $0.value.first?.displayArtist ?? "",
                              tracks: $0.value.sorted { ($0.discNumber ?? 0, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 0, $1.trackNumber ?? 0, $1.title) }) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var artists: [TrackGroup] {
        Dictionary(grouping: library.tracks) { $0.albumArtist ?? $0.displayArtist }
            .map { TrackGroup(name: $0.key, artist: $0.key, tracks: $0.value.sorted { ($0.displayAlbum, $0.trackNumber ?? 0) < ($1.displayAlbum, $1.trackNumber ?? 0) }) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Songs of one album or artist.
struct TrackListView: View {
    @EnvironmentObject var player: PlayerController
    let title: String
    let tracks: [Track]

    var body: some View {
        List {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { player.play(tracks, startAt: i) } label: { TrackRow(track: t) }.buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
    }
}
