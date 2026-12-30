import SwiftUI
import SeemlessCore

/// A playlist's artwork: four different album covers in a square, or one when it has fewer.
struct PlaylistArtwork: View {
    @EnvironmentObject var library: LibraryModel
    let playlist: Playlist
    var size: CGFloat? = nil
    var corner: CGFloat = 8
    /// A mix's cover without its name, where the page writes it.
    var plain = false

    var body: some View {
        let ids = library.playlistArtwork(playlist)
        Group {
            if playlist.artworkId == nil, let c = playlist.cover {
                MixCover(id: c.id, bold: c.bold, light: c.light, corner: 0, plain: plain)
            } else if ids.count == 4 {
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

extension Playlist {
    /// The cover of the mix it follows.
    var cover: (id: String, bold: String, light: String)? {
        guard let id = mix?.id else { return nil }
        let n = SeemlessMix.name(id)
        // with the user's own name if they changed it
        if let n, name == "\(n.bold) \(n.light)" || (id == SeemlessMix.rotation && name == Rotation.name) { return (id, n.bold, n.light) }
        return (id, name, "")
    }
}

/// A cell of the playlist grid.
struct PlaylistCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let playlist: Playlist
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlaylistArtwork(playlist: playlist).zoomCover(8)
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

/// A song in a playlist: the row of the album page (artwork, title, artist, heart, menu; a tap plays) without the
/// track number, which means nothing outside its album, and with the album's name instead.
struct PlaylistTrackRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.editMode) private var editMode
    let track: Track
    let onPlay: () -> Void
    let onEdit: () -> Void
    let onInfo: () -> Void

    private var editing: Bool { editMode?.wrappedValue.isEditing == true }
    private var state: String? { track.isPlaceholder ? "Not on this iPhone" : library.isAvailable(track) ? nil : "File missing" }

    var body: some View {
        let playing = player.current?.id == track.id
        let line = [state, track.displayArtist, track.album].compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 12) {
            ArtworkImage(trackId: track.id, size: 48, corner: 6)
                .overlay {
                    if playing {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
                        Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").font(.subheadline).foregroundStyle(.white)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).foregroundStyle(playing ? Theme.accent : .primary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Text(line).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // while the list is being rearranged, iOS puts its handles here
            if !editing {
                HStack(spacing: 4) {
                    Menu { TrackMenu(track: track, onEditTags: onEdit, onInfo: onInfo) } label: {
                        Image(systemName: "ellipsis").foregroundStyle(Theme.secondaryText).frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .menuOrder(.fixed).buttonStyle(.borderless)
                    .accessibilityLabel("More for \(track.title)")
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !editing { onPlay() } }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Play", onPlay)
        .contextMenu { TrackMenu(track: track, onEditTags: onEdit, onInfo: onInfo) }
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
