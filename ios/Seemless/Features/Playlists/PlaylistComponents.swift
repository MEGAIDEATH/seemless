import SwiftUI
import SeemlessCore

/// A playlist's artwork: four different album covers in a square, or one when it has fewer.
struct PlaylistArtwork: View {
    @EnvironmentObject var library: LibraryModel
    let playlist: Playlist
    var size: CGFloat? = nil
    var corner: CGFloat = 8

    var body: some View {
        let ids = library.playlistArtwork(playlist)
        Group {
            if ids.count == 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { tile(ids[0]); tile(ids[1]) }
                    HStack(spacing: 0) { tile(ids[2]); tile(ids[3]) }
                }
            } else {
                ArtworkImage(trackId: ids.first, corner: 0)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }

    private func tile(_ id: UUID) -> some View { ArtworkImage(trackId: id, corner: 0) }
}

/// A cell of the playlist grid.
struct PlaylistCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let playlist: Playlist
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlaylistArtwork(playlist: playlist)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(playlist.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    if playlist.favorite { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Theme.accent) }
                }
                Text(PlaylistCard.count(playlist)).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(playlist.name), \(PlaylistCard.count(playlist))\(playlist.favorite ? ", favourite" : "")")
    }
    static func count(_ p: Playlist) -> String { "\(p.trackIds.count) song\(p.trackIds.count == 1 ? "" : "s")" }
}

/// A song in a playlist: its track number, artwork, title and artist. (No heart, no length.)
struct PlaylistTrackRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var numberWidth: CGFloat = 24
    let track: Track

    var body: some View {
        let playing = player.current?.id == track.id
        HStack(spacing: 12) {
            Text(track.trackNumber.map(String.init) ?? "")
                .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                .frame(minWidth: numberWidth, alignment: .trailing)
            ArtworkImage(trackId: track.id, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.body).foregroundStyle(playing ? Theme.accent : .primary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Text(track.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 8)
            if track.isPlaceholder { Text("Not on this iPhone").font(.caption2).foregroundStyle(Theme.secondaryText) }
            else if !library.isAvailable(track) {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.yellow).accessibilityLabel("File missing")
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([track.trackNumber.map { "Track \($0)" }, track.title, track.displayArtist, track.isPlaceholder ? "not on this iPhone" : library.isAvailable(track) ? nil : "file missing"].compactMap { $0 }.joined(separator: ", "))
    }
}

/// "Add to Playlist" for a group of local songs (one song, an album, an artist): a new playlist or an
/// existing one; songs already in it are not added again.
struct AddToPlaylistMenu: View {
    @EnvironmentObject var library: LibraryModel
    let title: String
    let systemImage: String
    let newName: String
    let ids: () -> [UUID]

    var body: some View {
        Menu {
            Button { library.createPlaylist(newName, trackIds: PlaylistAdding.newTracks(ids(), existing: [])) } label: { Label("New Playlist", systemImage: "plus") }
            ForEach(library.playlistsForPicking) { p in
                Button { library.addToPlaylist(p.id, ids()) } label: { Label(p.name, systemImage: p.favorite ? "heart.fill" : "music.note.list") }
            }
        } label: { Label(title, systemImage: systemImage) }
    }
}

/// The three ways to add from a song: the song, its album, everything by its artist.
struct AddSongAlbumArtistMenus: View {
    @EnvironmentObject var library: LibraryModel
    let track: Track

    var body: some View {
        let _ = MainThreadProbe.count("AddMenus")
        AddToPlaylistMenu(title: "Add to Playlist", systemImage: "music.note.list", newName: track.title) { [track.id] }
        if let album = library.index.album(of: track.id), !album.isUnknownAlbum, album.trackCount > 1 {
            AddToPlaylistMenu(title: "Add Album to Playlist", systemImage: "square.stack", newName: album.title) { album.trackIds }
            if let artist = library.index.artists[album.artistId], !PrimaryArtist.isCompilation(artist.name),
               artist.name != "Unknown Artist", artist.trackIds.count > album.trackCount {
                AddToPlaylistMenu(title: "Add Artist to Playlist", systemImage: "music.mic", newName: artist.name) { artist.trackIds }
            }
        }
    }
}
