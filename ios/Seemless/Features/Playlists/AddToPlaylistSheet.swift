import SwiftUI
import SeemlessCore

/// Adding music to one playlist: search the library, then add songs, whole albums or everything by an
/// artist. Only local songs can be added; each song goes in once, and what was just added can be taken
/// back by tapping its check mark.
struct AddToPlaylistSheet: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let playlistId: UUID

    enum Source: String, CaseIterable, Identifiable {
        case library = "Library", favourites = "Favourites", recent = "Recently Played"
        var id: String { rawValue }
    }
    enum Focus: Equatable { case artist(ArtistID), album(AlbumID) }

    @State private var query = ""
    @State private var source: Source = .library
    @State private var focus: Focus?
    /// Songs added while this sheet is open, in order (for the title and for taking an add back).
    @State private var added: [UUID] = []
    @FocusState private var searching: Bool

    private var playlist: Playlist? { library.playlists.first { $0.id == playlistId } }

    var body: some View {
        VStack(spacing: 12) {
            header
            if focus == nil {
                searchBar
                Picker("Source", selection: $source) { ForEach(Source.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("addToPlaylist.source")
            }
            ThemedList {
                if let focus { focused(focus) } else { results }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        }
        .padding(.top, 16)
        .themedBackground()
        .presentationDragIndicator(.visible)
    }

    // MARK: header and search

    private var title: String {
        let name = playlist?.name ?? ""
        if added.isEmpty { return "Add to “\(name)”" }
        return "\(added.count) song\(added.count == 1 ? "" : "s") added to “\(name)”"
    }

    private var header: some View {
        HStack(spacing: 12) {
            circleButton("chevron.left", label: "Back", filled: false) { focus = nil }
                .opacity(focus == nil ? 0 : 1).disabled(focus == nil)
            Text(title).font(.headline).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("addToPlaylist.title")
            circleButton("checkmark", label: "Done", filled: true) { dismiss() }
                .accessibilityIdentifier("addToPlaylist.done")
        }
        .padding(.horizontal, 16)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
                TextField("Songs, albums, artists", text: $query)
                    .focused($searching).submitLabel(.search).autocorrectionDisabled()
                    .accessibilityIdentifier("addToPlaylist.search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondaryText) }
                        .buttonStyle(.borderless).accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(themeObserver.palette.card, in: Capsule())
            if searching || !query.isEmpty {
                circleButton("xmark", label: "Cancel Search", filled: false) { query = ""; searching = false }
            }
        }
        .padding(.horizontal, 16)
        .animation(.easeOut(duration: 0.15), value: searching)
    }

    private func circleButton(_ icon: String, label: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.semibold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .frame(width: 44, height: 44)
                .background(filled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(themeObserver.palette.card), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: results

    private struct Found { var songs: [Track] = []; var albums: [AlbumSummary] = []; var artists: [ArtistSummary] = [] }

    /// What the chosen source holds that matches the search (all of it without a search).
    private func found() -> Found {
        let index = library.index
        let q = query.trimmingCharacters(in: .whitespaces)
        func matches(_ t: Track) -> Bool { q.isEmpty || (index.searchText[t.id] ?? "").contains(TextKey.fold(q)) }
        switch source {
        case .library:
            guard !q.isEmpty else { return Found(songs: library.recentlyPlayed(limit: 25)) }
            let r = index.search(q, limit: 40)
            return Found(songs: index.tracks(r.songs), albums: r.albums.compactMap { index.albums[$0] }, artists: r.artists.compactMap { index.artists[$0] })
        case .favourites:
            let songs = library.tracks.filter { $0.favorite && matches($0) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return grouped(songs, index)
        case .recent:
            return grouped(library.recentlyPlayed(limit: 100).filter(matches), index)
        }
    }

    /// Songs plus the albums and artists they belong to (in the order first met).
    private func grouped(_ songs: [Track], _ index: LibraryIndex) -> Found {
        var albums: [AlbumSummary] = [], artists: [ArtistSummary] = []
        for t in songs {
            guard let a = index.album(of: t.id) else { continue }
            if !a.isUnknownAlbum, !albums.contains(where: { $0.id == a.id }) { albums.append(a) }
            if let ar = index.artists[a.artistId], !artists.contains(where: { $0.id == ar.id }) { artists.append(ar) }
        }
        return Found(songs: songs, albums: Array(albums.prefix(12)), artists: Array(artists.prefix(8)))
    }

    /// Up to three names from the library that start with what was typed.
    private func suggestions(_ f: Found) -> [String] {
        let q = TextKey.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        var out: [String] = []
        for name in f.artists.map(\.name) + f.albums.map(\.title) + f.songs.map(\.title) where TextKey.fold(name).hasPrefix(q) && TextKey.fold(name) != q {
            if !out.contains(where: { TextKey.fold($0) == TextKey.fold(name) }) { out.append(name) }
            if out.count == 3 { break }
        }
        return out
    }

    @ViewBuilder private var results: some View {
        let f = found()
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        ForEach(suggestions(f), id: \.self) { s in
            Button { query = s } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                    suggestionText(s)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search for \(s)")
        }
        if f.songs.isEmpty && f.albums.isEmpty && f.artists.isEmpty {
            Text(emptyText(typed)).font(.subheadline).foregroundStyle(Theme.secondaryText)
        }
        if !typed && source == .library {
            PlaylistSuggestionSection(playlistId: playlistId, onAdd: { add($0) }, onOpen: { page in dismiss(); library.pendingPage = page })
        }
        if !typed && source == .library && !f.songs.isEmpty {
            Text("Recently Played").font(.headline).accessibilityAddTraits(.isHeader)
        }
        ForEach(f.artists) { a in
            row(art: a.artworkTrackId, round: true, title: a.name, kind: "Artist", ids: a.trackIds, open: { focus = .artist(a.id) })
        }
        ForEach(f.albums) { a in
            row(art: a.artworkTrackId, title: a.title, kind: "Album · \(a.artist)", ids: a.trackIds, open: { focus = .album(a.id) })
        }
        ForEach(f.songs) { t in
            row(art: t.id, title: t.title, kind: "Song · \(t.displayArtist)", ids: [t.id])
        }
    }

    private func suggestionText(_ s: String) -> Text {
        let n = min(query.trimmingCharacters(in: .whitespaces).count, s.count)
        return Text(String(s.prefix(n))).foregroundColor(.primary) + Text(String(s.dropFirst(n))).foregroundColor(Theme.secondaryText)
    }

    private func emptyText(_ typed: Bool) -> String {
        if typed { return "Nothing in your library matches “\(query)”." }
        switch source {
        case .library: return "Search for songs, albums or artists in your library."
        case .favourites: return "No favourite songs yet."
        case .recent: return "Nothing played yet."
        }
    }

    @ViewBuilder private func focused(_ f: Focus) -> some View {
        let index = library.index
        switch f {
        case .artist(let id):
            if let a = index.artists[id] {
                row(art: a.artworkTrackId, round: true, title: "All Songs by \(a.name)", kind: "\(a.trackIds.count) song\(a.trackIds.count == 1 ? "" : "s")", ids: a.trackIds)
                ForEach(a.albumIds.compactMap { index.albums[$0] }) { al in
                    row(art: al.artworkTrackId, title: al.title, kind: ["Album", al.year.map(String.init)].compactMap { $0 }.joined(separator: " · "), ids: al.trackIds, open: { focus = .album(al.id) })
                }
            }
        case .album(let id):
            if let al = index.albums[id] {
                row(art: al.artworkTrackId, title: al.title, kind: "Whole album · \(al.trackCount) song\(al.trackCount == 1 ? "" : "s")", ids: al.trackIds)
                ForEach(index.tracks(al.trackIds)) { t in
                    row(art: t.id, title: t.title, kind: [t.trackNumber.map { "Track \($0)" }, t.displayArtist].compactMap { $0 }.joined(separator: " · "), ids: [t.id])
                }
            }
        }
    }

    // MARK: rows

    /// Artwork, name and kind; the trailing button adds (plus) or shows that it is in (check). Rows
    /// with `open` lead to the songs of that artist or album.
    private func row(art: UUID?, round: Bool = false, title: String, kind: String, ids: [UUID], open: (() -> Void)? = nil) -> some View {
        let existing = playlist?.trackIds ?? []
        let isIn = PlaylistAdding.allPresent(ids, in: existing)
        let canUndo = isIn && !ids.isEmpty && Set(ids).isSubset(of: Set(added))
        return HStack(spacing: 12) {
            Button { if let open { open() } else if !isIn { add(ids) } } label: {
                HStack(spacing: 12) {
                    ArtworkImage(trackId: art, size: 52, corner: round ? 26 : 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body).lineLimit(1)
                        Text(kind).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if open != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(kind)")
            .accessibilityHint(open != nil ? "Shows the songs" : "")
            Button {
                if canUndo { undo(ids) } else if !isIn { add(ids) }
            } label: {
                Image(systemName: isIn ? "checkmark" : "plus.circle")
                    .font(.title3.weight(isIn ? .semibold : .regular))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .disabled(isIn && !canUndo)
            .accessibilityLabel(isIn ? (canUndo ? "Added, tap to remove" : "In the playlist") : "Add \(title)")
        }
    }

    private func add(_ ids: [UUID]) {
        let new = library.addNewToPlaylist(playlistId, ids)
        added += new
        if !new.isEmpty { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    private func undo(_ ids: [UUID]) {
        library.removeRecentlyAdded(playlistId, ids)
        added = PlaylistAdding.removingLast(ids, from: added)
    }
}
