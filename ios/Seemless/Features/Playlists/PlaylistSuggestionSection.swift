import SwiftUI
import SeemlessCore

/// "You Might Also Like" in Add to Playlist: a few of the user's own songs that go with the playlist, then a few
/// of the catalogue, which are marked as not in the library and can be got or opened, never added as if they were files.
struct PlaylistSuggestionSection: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var service: PlaylistSuggestionService
    @EnvironmentObject var access: AppleMusicAccess
    @Environment(\.openURL) private var openURL
    let playlistId: UUID
    let onAdd: ([UUID]) -> Void
    let onOpen: (PageRoute) -> Void
    @State private var all = false
    @State private var selecting = false
    @State private var chosen: Set<UUID> = []

    var body: some View {
        let r = service.results[playlistId] ?? .init()
        let local = r.local.compactMap { s in library.track(s.trackId).map { (song: $0, reason: s.reason) } }
        let shown = Array(local.prefix(all || selecting ? local.count : 4))
        Group {
            if !local.isEmpty || !r.catalogue.isEmpty { title(canSelect: local.count > 1) }
            ForEach(shown, id: \.song.id) { s in localRow(s.song, s.reason) }
            if local.count > 4 && !all && !selecting {
                Button("Show \(local.count - 4) More") { withAnimation { all = true } }.font(.subheadline).foregroundStyle(Theme.accent).buttonStyle(.borderless)
            }
            if !r.catalogue.isEmpty && !selecting {
                Text("On Apple Music, not in your library").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityAddTraits(.isHeader)
                ForEach(r.catalogue) { catalogueRow($0) }
            }
        }
        .onAppear { service.update(playlistId) }
        .onChange(of: library.playlists.first { $0.id == playlistId }?.trackIds) { _ in service.update(playlistId) }
    }

    private func title(canSelect: Bool) -> some View {
        HStack {
            Text("You Might Also Like").font(.headline).accessibilityAddTraits(.isHeader).accessibilityIdentifier("suggestions.title")
            Spacer()
            if selecting {
                Button(chosen.isEmpty ? "Cancel" : "Add \(chosen.count) Song\(chosen.count == 1 ? "" : "s")") {
                    // in the order they are shown
                    let ids = (service.results[playlistId]?.local ?? []).map(\.trackId).filter(chosen.contains)
                    take(ids); chosen = []; selecting = false
                }
                .accessibilityIdentifier("suggestions.addSelected")
            } else if canSelect { Button("Select") { selecting = true }.accessibilityIdentifier("suggestions.select") }
        }
        .font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
    }

    private func take(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        service.added(library.index.tracks(ids)); onAdd(ids)
    }

    private func localRow(_ t: Track, _ reason: String) -> some View {
        let on = chosen.contains(t.id)
        return HStack(spacing: 12) {
            Button { if selecting { toggle(t.id) } else { take([t.id]) } } label: {
                HStack(spacing: 12) {
                    if selecting { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Theme.accent : Theme.secondaryText) }
                    ArtworkImage(trackId: t.id, size: 52, corner: 6)
                    words(t.title, "\(t.displayArtist) · \(reason)")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(t.title), \(t.displayArtist), \(reason)")
            .accessibilityAddTraits(on ? .isSelected : [])
            if !selecting {
                HStack(spacing: 0) {
                    Menu {
                        if let al = library.index.album(of: t.id) {
                            Button { onOpen(.artistsProfile(OnlineArtist(name: PrimaryArtist.withoutFeaturing(t.albumArtist ?? t.artist ?? al.artist), catalogueId: t.catalogue?.artistId))) } label: { Label("Artists Profile", systemImage: "music.mic") }
                            Button { onOpen(.artist(al.artistId)) } label: { Label("Artist in Your Library", systemImage: "music.note.house") }
                            Button { onOpen(.album(al.id)) } label: { Label("Go to Album", systemImage: "square.stack") }
                        }
                        Button { withAnimation { service.ignore(t, for: playlistId) } } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
                    } label: { dots }
                    .accessibilityLabel("Actions for \(t.title)")
                    Button { take([t.id]) } label: { Image(systemName: "plus.circle").font(.title3).foregroundStyle(Theme.accent).frame(width: 44, height: 44) }
                        .accessibilityLabel("Add \(t.title)")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func catalogueRow(_ s: PlaylistSuggestions.Catalogue) -> some View {
        let i = s.item
        return HStack(spacing: 12) {
            RemoteArtwork(url: i.artwork(pixels: 200), size: 52, corner: 6)
                .overlay(alignment: .bottomTrailing) { Image(systemName: "cloud.fill").font(.caption2).foregroundStyle(.white).padding(3).background(Circle().fill(.black.opacity(0.6))).padding(2) }
            words(i.name, "\(i.artist ?? "") · \(s.reason)")
            HStack(spacing: 0) {
                Menu {
                    if let a = i.artist { Button { onOpen(.catalogue(OnlineArtist(name: PrimaryArtist.withoutFeaturing(a), catalogueId: i.artistId))) } label: { Label("Artists Profile", systemImage: "music.mic") } }
                    if let r = i.releaseOfSong { Button { onOpen(.release(r)) } label: { Label("Go to Album", systemImage: "square.stack") } }
                    if let u = i.appleMusicURL { Button { openURL(u) } label: { Label("Play in Apple Music", systemImage: "arrow.up.forward.app") } }
                    if access.ready { AddToAppleMusicButton(item: i) }
                    Button { withAnimation { service.ignore(i, for: playlistId) } } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
                } label: { dots }
                .accessibilityLabel("Actions for \(i.name)")
                GetSongButton(item: i)
            }
            .buttonStyle(.borderless)
        }
        .accessibilityElement(children: .contain)
    }

    private var dots: some View { Image(systemName: "ellipsis").foregroundStyle(Theme.secondaryText).frame(width: 32, height: 44).contentShape(Rectangle()) }
    private func words(_ title: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body).lineLimit(1)
            Text(line).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func toggle(_ id: UUID) { if chosen.remove(id) == nil { chosen.insert(id) } }
}
