import SwiftUI
import SeemlessCore

/// An album's page: the artwork large at the top, title, artist, Shuffle / Play / Add to Playlist, the description when one is known, the numbered songs,
/// and the album's details below them, apart from the songs.
struct AlbumDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var info: ArtistInfoService
    @EnvironmentObject var motion: MotionArtworkService
    @Environment(\.openURL) private var openURL
    let albumId: AlbumID
    @State private var editingTrack: Track?
    @State private var trackInfo: Track?
    @State private var editingAlbum = false
    @State private var albumTint: Color?
    @State private var details: AlbumInfo?
    @State private var showDescription = false
    @ObservedObject private var own = OwnArtwork.shared

    var body: some View {
        Group {
            if let album = library.index.albums[albumId] { content(album) }
            else { ContentUnavailableNote(title: "Album not found", text: "It may have been removed from the library or renamed.") }
        }
        .themedBackground()
        .navigationTitle(library.index.albums[albumId]?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
        .sheet(item: $editingTrack) { TagEditorView(trackId: $0.id) }
        .sheet(item: $trackInfo) { TrackInfoView(trackId: $0.id) }
        .sheet(isPresented: $editingAlbum) { AlbumEditorView(albumId: albumId) }
        .sheet(isPresented: $showDescription) { descriptionSheet }
        .task(id: "\(albumId)\(library.settings.accentMode)\(library.artworkRevision)") { await loadTint() }
        .task(id: "\(albumId)\(library.settings.onlineMetadata)\(info.store.profiles.count)") { await loadDetails() }
    }

    private var accent: Color { albumTint ?? Theme.accent }

    private func content(_ album: AlbumSummary) -> some View {
        let tracks = library.index.tracks(album.trackIds)
        let discs = Array(Set(tracks.map { $0.discNumber ?? 1 })).sorted()
        let mixedArtists = Set(tracks.map(\.displayArtist)).count > 1
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header(album, tracks: tracks)
                if let text = details?.summary?.extract {
                    Button { showDescription = true } label: {
                        HStack(alignment: .lastTextBaseline, spacing: 4) {
                            Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2).multilineTextAlignment(.leading)
                            Text("MORE").font(.caption.weight(.bold)).foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16).padding(.bottom, 12)
                    .accessibilityHint("Shows the album's description")
                    .accessibilityIdentifier("albumDetail.description")
                }
                Divider().padding(.leading, 16)
                ForEach(discs, id: \.self) { disc in
                    if discs.count > 1 {
                        Text("Disc \(disc)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(tracks.filter { ($0.discNumber ?? 1) == disc }) { t in
                        AlbumTrackRow(track: t, album: album, accent: accent, showArtwork: mixedArtists,
                                      onPlay: { player.play(tracks, startAt: tracks.firstIndex(of: t) ?? 0, shuffle: false) },
                                      onEdit: { editingTrack = t }, onInfo: { trackInfo = t })
                            .padding(.horizontal, 16).padding(.vertical, 10)
                        Divider().padding(.leading, mixedArtists ? 100 : 52)
                    }
                }
                footer(album, tracks: tracks)
            }
        }
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            // the title stays the navigation bar's name (for VoiceOver and tests) but is not drawn over the artwork
            ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                AlbumHeart(album: album)
                Menu { AlbumMenu(album: album, onEdit: { editingAlbum = true }) } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 34, height: 34).background(Circle().fill(.ultraThinMaterial))
                }
                .accessibilityLabel("Album actions")
            }
        }
    }

    private func header(_ album: AlbumSummary, tracks: [Track]) -> some View {
        let subject = OwnArtwork.Subject.album(album.id), art = library.track(album.artworkTrackId ?? UUID())
        let picture: HeaderPicture
        if let u = own.picture(subject) { picture = .file(u) } else { picture = .song(album.artworkTrackId) }
        let clip: URL? = own.clip(subject) ?? (art?.artworkEdited == true ? nil : motion.clip(album: album.id))
        return MeltHeader(picture: picture, clip: clip,
                          aspect: own.aspect(subject), page: Theme.background) { VStack(spacing: 6) {
            Text(album.title).font(.title2.weight(.bold)).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("albumDetail.title")
                .padding(.horizontal, 20)
            NavigationLink { ArtistPage(artistId: album.artistId) } label: { Text(album.artist).font(.title3).foregroundStyle(accent) }
                .buttonStyle(.plain)
            HStack(spacing: 16) {
                Button { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } } label: {
                    Image(systemName: "shuffle").font(.body.weight(.semibold)).frame(width: 48, height: 48).background(Circle().fill(Theme.surface))
                }
                .accessibilityLabel("Shuffle")
                Button { player.play(tracks, startAt: 0, shuffle: false) } label: {
                    Label("Play", systemImage: "play.fill").font(.headline).foregroundStyle(Theme.isDark ? Color.black : Color.white)
                        .frame(minWidth: 150, minHeight: 48).padding(.horizontal, 12)
                        .background(Capsule().fill(Theme.isDark ? Color.white : accent))
                }
                .accessibilityIdentifier("albumDetail.play")
                AddToPlaylistMenu(title: "Add to Playlist", systemImage: "plus", newName: album.title) { album.trackIds }
                    .labelStyle(.iconOnly).font(.body.weight(.semibold))
                    .frame(width: 48, height: 48).background(Circle().fill(Theme.surface))
            }
            .tint(accent)
            .padding(.top, 8).padding(.bottom, 14)
        } }
        .overlay(alignment: .top) {
            Color.clear.frame(height: 200).allowsHitTesting(false).accessibilityElement()
                .accessibilityLabel(art?.hasArtwork == true ? "Artwork for \(album.title)" : "No artwork for \(album.title)")
        }
    }

    private func footer(_ album: AlbumSummary, tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let g = album.genre { Text(g) }
            // the files' own original date first, then MusicBrainz's
            let original = tracks.lazy.compactMap(\.dates.original).max { $0.count < $1.count } ?? details?.firstReleaseDate
            if let d = SongDates.display(original) { Text("Originally released \(d)") }
            if let e = album.editionYear { Text("This edition \(String(e))") }
            else if original == nil, let d = SongDates.display(tracks.lazy.compactMap(\.dates.release).first) ?? album.year.map(String.init) { Text(d) }
            Text(AlbumFacts.length(count: album.trackCount, durationMs: album.durationMs))
            if let tech = AlbumFacts.technical(tracks) { Text(tech) }
            if album.favoriteCount > 0 { Text("\(album.favoriteCount) favourite song\(album.favoriteCount == 1 ? "" : "s")") }
        }
        .font(.footnote).foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 28)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var descriptionSheet: some View {
        if let s = details?.summary, let album = library.index.albums[albumId] {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(s.extract).font(.body)
                        Button { if let u = URL(string: s.url) { openURL(u) } } label: { Text("\(s.attribution) — \(s.title)").font(.caption) }
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .padding(20)
                }
                .navigationTitle(album.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showDescription = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func loadDetails() async {
        guard let album = library.index.albums[albumId], !album.isUnknownAlbum else { details = nil; return }
        details = await info.albumInfo(artistKey: album.artistId.raw, album: album.title)
    }

    /// "Artwork of the album you're viewing": the album's colour, made readable on the theme.
    private func loadTint() async {
        guard library.settings.accentMode == .album, let id = library.index.albums[albumId]?.artworkTrackId else { albumTint = nil; return }
        let store = library.artworkStore
        let c = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
        albumTint = c.map { ThemeState.shared.readable($0) }
    }
}

/// The favourite heart of an album. Its songs keep their own.
struct AlbumHeart: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let album: AlbumSummary
    var body: some View {
        let on = library.isFavorite(album)
        Button { library.toggleFavorite(album) } label: {
            Image(systemName: on ? "heart.fill" : "heart").font(.body.weight(.semibold)).foregroundStyle(on ? Theme.accent : Color.primary)
                .frame(width: 34, height: 34).background(Circle().fill(.ultraThinMaterial))
        }
        .accessibilityLabel(on ? "Remove \(album.title) from favourite albums" : "Add \(album.title) to favourite albums")
        .accessibilityIdentifier("albumDetail.heart")
    }
}

/// A song on an album page: its number (or a speaker while it plays), title, the loop mark and the actions menu. Artwork and artist show when the album mixes artists.
struct AlbumTrackRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let track: Track
    let album: AlbumSummary
    let accent: Color
    var showArtwork = false
    let onPlay: () -> Void
    let onEdit: () -> Void
    let onInfo: () -> Void

    var body: some View {
        let playing = player.current?.id == track.id
        HStack(spacing: 12) {
            Group {
                if playing { Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(accent) }
                else { Text(track.trackNumber.map(String.init) ?? "–").foregroundStyle(Theme.secondaryText) }
            }
            .font(.subheadline.monospacedDigit())
            .frame(minWidth: 24, alignment: .trailing)
            if showArtwork { ArtworkImage(trackId: track.id, size: 40, corner: 5) }
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(2).foregroundStyle(playing ? accent : .primary)
                if track.displayArtist != album.artist {
                    Text(track.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if !library.loops(for: track.id).isEmpty { Image(systemName: "infinity").font(.caption).foregroundStyle(accent).accessibilityLabel("Has saved loops") }
            Menu { TrackMenu(track: track, onEditTags: onEdit, onInfo: onInfo) } label: {
                Image(systemName: "ellipsis").foregroundStyle(Theme.secondaryText).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More for \(track.title)")
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Play", onPlay)
        .contextMenu { TrackMenu(track: track, onEditTags: onEdit, onInfo: onInfo) }
    }
}
