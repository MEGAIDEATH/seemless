import SwiftUI
import SeemlessCore

/// Follow / Following for an artist (stored in the library; New gives followed artists more weight).
struct FollowButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let name: String
    var catalogueId: Int? = nil
    var compact = true

    var body: some View {
        let on = library.isFollowing(name)
        Button { library.setFollowing(name, !on, catalogueId: catalogueId) } label: {
            if compact { Image(systemName: on ? "star.fill" : "star") }
            else {
                Label(on ? "Following" : "Follow", systemImage: on ? "checkmark" : "plus").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7).background(Capsule().fill(Theme.surface.opacity(1.6)))
            }
        }
        .buttonStyle(.borderless)
        .tint(Theme.accent)
        .accessibilityLabel(on ? "Unfollow \(name)" : "Follow \(name)")
        .accessibilityIdentifier("follow.\(name)")
    }
}

/// An artist's picture, round unless `corner` says otherwise: from Apple Music (Online Discovery), else artwork from the library.
struct ArtistAvatar: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var pages: ArtistPageService
    let name: String
    var catalogueId: Int? = nil
    let size: CGFloat
    var corner: CGFloat? = nil

    var body: some View {
        let key = PrimaryArtist.key(name), corner = corner ?? size / 2
        Group {
            if let u = pages.pictureURL(key, pixels: 400) { RemoteArtwork(url: u.absoluteString, size: size, corner: corner, placeholder: "person.fill") }
            else if let id = library.index.artists[ArtistID(key)]?.artworkTrackId { ArtworkImage(trackId: id, size: size, corner: corner) }
            else { RemoteArtwork(url: nil, size: size, corner: corner, placeholder: "person.fill") }
        }
        .accessibilityHidden(true)
        .zoomCover(corner ?? size / 2)
        .task(id: "\(key)\(library.settings.onlineDiscovery)") { await pages.picture(name: name, key: key, catalogueId: catalogueId) }
    }
}

/// Opens the Artists Profile: for every place that shows the catalogue. The profile links to the user's own songs.
struct ArtistLink<Content: View>: View {
    @EnvironmentObject var library: LibraryModel
    let artist: OnlineArtist
    /// The page grows out of the artist's picture; not where there is only their name.
    var zooms = true
    @ViewBuilder let label: () -> Content
    var body: some View {
        Group {
            if zooms { ZoomLink { PageView(route: .catalogue(artist)) } label: { label() } } else { NavigationLink { PageView(route: .catalogue(artist)) } label: { label() } }
        }
        .buttonStyle(.plain)
    }
}

/// One song of a list that mixes the library and the catalogue.
struct SongEntry: Identifiable, Equatable {
    let id: String
    var title: String
    var subtitle: String
    var durationMs: Int64?
    /// The song in the library; nil when only the catalogue has it.
    var local: UUID?
    var item: CatalogueItem?
}

/// Rows in columns of four that scroll sideways, as in the design reference; one column on its own is full width.
struct RowColumns<Item: Identifiable, Row: View>: View {
    let items: [Item]
    var perColumn = 4
    @ViewBuilder let row: (Item) -> Row
    @State private var width: CGFloat = 0

    var body: some View {
        let columns = stride(from: 0, to: items.count, by: perColumn).map { Array(items[$0..<min($0 + perColumn, items.count)]) }
        let w = max(200, columns.count > 1 ? width - 48 : width - 32)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                    VStack(spacing: 0) {
                        ForEach(c) { i in
                            row(i)
                            if i.id != c.last?.id { Divider().padding(.leading, 62) }
                        }
                    }
                    .frame(width: w)
                }
            }
            .snapTargets()
            .padding(.horizontal, 16)
        }
        .snapping()
        .background(GeometryReader { g in
            Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $0 }
        })
    }
}

private extension View {
    @ViewBuilder func snapTargets() -> some View { if #available(iOS 17, *) { scrollTargetLayout() } else { self } }
    @ViewBuilder func snapping() -> some View { if #available(iOS 17, *) { scrollTargetBehavior(.viewAligned) } else { self } }
}

/// A compact song row: artwork, title, artist and album, then the length and the menu. Tapping plays a song of the library and opens the details of another.
struct SongEntryRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let entry: SongEntry
    let play: (Track) -> Void
    let open: (CatalogueItem) -> Void
    @State private var editing: Track?
    @State private var info: Track?

    var body: some View {
        let track = entry.local.flatMap { library.track($0) }
        HStack(spacing: 6) {
            Button { if let track { play(track) } else if let i = entry.item { open(i) } } label: {
                HStack(spacing: 12) {
                    if let track { ArtworkImage(trackId: track.id, size: 50, corner: 6) }
                    else { RemoteArtwork(url: entry.item?.artwork(pixels: 200), size: 50, corner: 6) }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(entry.title).font(.body).lineLimit(1)
                            if entry.item?.explicit == true { Image(systemName: "e.square.fill").font(.caption2).foregroundStyle(Theme.secondaryText).accessibilityLabel("Explicit") }
                        }
                        Text(entry.subtitle).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if let ms = entry.durationMs { Text(formatTime(ms)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondaryText).lineLimit(1).fixedSize() }
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityHint(track == nil ? "Not in your library. Shows the song." : "Plays the song")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("song.\(entry.title)")
            Menu {
                if let track { TrackMenu(track: track, onEditTags: { editing = track }, onInfo: { info = track }) }
                else if let i = entry.item { CatalogueMenu(item: i, details: { open(i) }) }
            } label: { Image(systemName: "ellipsis").frame(width: 32, height: 44).contentShape(Rectangle()) }
            .tint(Theme.secondaryText)
            .accessibilityLabel("Actions for \(entry.title)")
        }
        .padding(.vertical, 6)
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }
}

/// What can be done with a song or release that is not in the library.
struct CatalogueMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var access: AppleMusicAccess
    let item: CatalogueItem
    var details: (() -> Void)?

    var body: some View {
        if let a = item.artist {
            let lead = OnlineArtist(name: PrimaryArtist.withoutFeaturing(a), catalogueId: item.artistId)
            Button { library.pendingPage = .catalogue(lead) } label: { Label("Artists Profile", systemImage: "music.mic") }
            let on = library.isFollowing(lead.name)
            Button { library.setFollowing(lead.name, !on, catalogueId: item.artistId) } label: { Label(on ? "Unfollow Artist" : "Follow Artist", systemImage: on ? "star.slash" : "star") }
        }
        if let r = item.releaseOfSong { Button { library.pendingPage = .release(r) } label: { Label("Go to Album", systemImage: "square.stack") } }
        CopyLinkButton(item: item)
        if item.kind == .album { Button { library.pendingLinks = LinkRequest(subject: .album(item)) } label: { Label("Links of Its Songs…", systemImage: "list.bullet") } }
        if access.ready { AddToAppleMusicButton(item: item) }
        if let details { Button(action: details) { Label("Details", systemImage: "info.circle") } }
    }
}

extension CatalogueItem {
    /// The album a catalogue song is on, as far as the song's own entry describes it.
    var releaseOfSong: CatalogueItem? {
        guard kind == .track, let albumId, let album else { return nil }
        var a = CatalogueItem(kind: .album, name: album)
        a.albumId = albumId; a.artistId = artistId; a.artist = albumArtist ?? artist; a.artworkURL = artworkURL; a.albumURL = albumURL
        a.trackCount = trackCount; a.genre = genre; a.releaseDate = releaseDate
        return a
    }
    var released: String? { NewMusic.date(releaseDate)?.formatted(date: .abbreviated, time: .omitted) }
}

/// A release in a shelf: artwork, name, artist, kind and its release date.
struct ReleaseCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let item: CatalogueItem
    var artist = true
    var isNew = false
    var size: CGFloat = 160
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            RemoteArtwork(url: item.artwork(pixels: 600), size: size, corner: 10)
                .overlay(alignment: .bottomLeading) { if isNew { NewMark().padding(8) } }
                .zoomCover(10)
            Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1).padding(.top, 3)
            if artist { Text(item.artist ?? "").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1) }
            Text([item.releaseFormat, item.released].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Marks a release that came out since the last visit.
struct NewMark: View {
    var body: some View {
        Text("NEW").font(.caption2.weight(.heavy)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(Color.red))
            .accessibilityLabel("New since your last visit")
    }
}

/// A sideways shelf of releases, each opening its page.
struct ReleaseShelf: View {
    let items: [(item: CatalogueItem, isNew: Bool)]
    var artist = true
    var size: CGFloat = 160
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items, id: \.item.id) { r in
                    ZoomLink { ReleaseView(release: r.item) } label: { ReleaseCell(item: r.item, artist: artist, isNew: r.isNew, size: size) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("release.\(r.item.name)")
                        .contextMenu { CatalogueMenu(item: r.item) }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// Everything the catalogue says about a song, with its Apple Music link and Follow.
struct CatalogueDetailSheet: View {
    @EnvironmentObject var access: AppleMusicAccess
    @EnvironmentObject var library: LibraryModel
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dismiss) private var dismiss
    let item: CatalogueItem

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                Section {
                    HStack(spacing: 14) {
                        RemoteArtwork(url: item.artwork(pixels: 600), size: 110, corner: 10)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.headline)
                            if let a = item.artist { Text(a).foregroundStyle(Theme.secondaryText) }
                            if item.kind == .track, let al = item.album { Text(al).font(.subheadline).foregroundStyle(Theme.secondaryText) }
                        }
                    }
                    Label("Not in your library", systemImage: "icloud").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Section("Details") {
                    if let d = NewMusic.date(item.releaseDate) { LabeledContent("Released", value: d.formatted(date: .long, time: .omitted)) }
                    if let g = item.genre { LabeledContent("Genre", value: g) }
                    if let n = item.trackNumber { LabeledContent("Track", value: item.trackCount.map { "\(n) of \($0)" } ?? "\(n)") }
                    if item.kind == .album, let n = item.trackCount { LabeledContent("Songs", value: "\(n)") }
                    if let ms = item.durationMs { LabeledContent("Length", value: formatTime(ms)) }
                    if let e = item.explicit { LabeledContent("Explicit", value: e ? "Yes" : "No") }
                }
                Section {
                    if let r = item.releaseOfSong { NavigationLink { ReleaseView(release: r) } label: { Label("Show Album", systemImage: "square.stack") } }
                    CopyLinkButton(item: item)
                    if let r = item.releaseOfSong { CopyLinkButton(item: r, title: "Copy Album Link") }
                    if access.ready { AddToAppleMusicButton(item: item) }
                    if let a = item.artist {
                        let lead = PrimaryArtist.withoutFeaturing(a)
                        NavigationLink { ArtistsProfileView(artist: OnlineArtist(name: lead, catalogueId: item.artistId)) } label: { Label(lead, systemImage: "music.mic") }
                        FollowButton(name: lead, catalogueId: item.artistId, compact: false)
                    }
                }
            }
            .navigationTitle(item.kind == .album ? "Release" : "Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Adds a song or release to the user's own Apple Music library. Only shown while Seemless is connected to it.
struct AddToAppleMusicButton: View {
    @EnvironmentObject var access: AppleMusicAccess
    @EnvironmentObject var library: LibraryModel
    let item: CatalogueItem
    var body: some View {
        let done = access.added.contains(item.id)
        Button {
            let access = access, library = library, item = item
            Task { @MainActor in if let why = await access.add(item) { library.notice = why } }
        } label: { Label(done ? "In Your Apple Music Library" : "Add to Apple Music Library", systemImage: done ? "checkmark" : "plus.rectangle.on.rectangle") }
        .disabled(done)
    }
}
