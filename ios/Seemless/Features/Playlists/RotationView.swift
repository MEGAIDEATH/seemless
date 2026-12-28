import SwiftUI
import SeemlessCore

/// Rotation's cover: the covers in it on a turning record.
struct RotationArtwork: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let tracks: [Track]
    var size: CGFloat? = nil
    var corner: CGFloat = 12

    var body: some View {
        GeometryReader { g in
            let s = g.size.width, a = Theme.accent
            ZStack {
                LinearGradient(colors: [a.mix(.white, 0.15), a.mix(.black, 0.65)], startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(0..<3, id: \.self) { i in Circle().strokeBorder(.white.opacity(0.16 - Double(i) * 0.04), lineWidth: 1).frame(width: s * (0.9 + CGFloat(i) * 0.18)) }
                MixArtwork(trackIds: tracks.map(\.id), size: s * 0.74).rotationEffect(.degrees(-14)).clipShape(Circle())
                Circle().fill(.black.opacity(0.35)).frame(width: s * 0.26)
                Circle().strokeBorder(.white.opacity(0.8), lineWidth: max(1, s * 0.012)).frame(width: s * 0.26)
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: s * 0.12, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: s, height: s)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Rotation as a wide card (Playlists).
struct RotationCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var collections: PersonalCollections
    var body: some View {
        if !collections.rotation.isEmpty {
            HStack(spacing: 14) {
                RotationArtwork(tracks: collections.rotation, size: 84, corner: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text("MADE FOR YOU").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                    Text(Rotation.name).font(.title3.weight(.bold))
                    Text("What you are into now, always moving on.").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(12)
            .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rotation, \(collections.rotation.count) songs")
        }
    }
}

struct RotationView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections

    /// The genre Rotation keeps to: found in the listening, or chosen here.
    private var genreMenu: some View {
        Menu {
            Button { collections.setRotationGenre(nil) } label: { Label("Follow My Listening", systemImage: collections.rotationGenreIsChosen ? "waveform" : "checkmark") }
            Section("Keep To") {
                ForEach(collections.rotationGenres) { g in
                    Button { collections.setRotationGenre(g) } label: {
                        if collections.rotationGenreIsChosen && collections.rotationGenre == g { Label(g.name, systemImage: "checkmark") } else { Text(g.name) }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(collections.rotationGenre?.name ?? "All Genres"); Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).padding(.horizontal, 14).frame(minHeight: 36)
            .background(Capsule().fill(Theme.surface))
        }
        .accessibilityLabel("Rotation genre: \(collections.rotationGenre?.name ?? "all genres")").accessibilityIdentifier("rotation.genre")
    }

    var body: some View {
        let ts = collections.rotation
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 10) {
                    RotationArtwork(tracks: ts, size: 230, corner: 18).shadow(color: .black.opacity(0.25), radius: 14, y: 8).padding(.top, 8)
                    Text(Rotation.name).font(.title.weight(.bold))
                    Text("The songs you are enjoying now, some you have come back to and a few you have not heard yet. It moves on as you listen.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    Text(["\(ts.count) songs", collections.rotationUpdatedAt.map { "updated \($0.formatted(.relative(presentation: .named)))" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("rotation.count")
                    if !collections.rotationGenres.isEmpty { genreMenu }
                    if let n = collections.rotationNote {
                        Label(n, systemImage: "info.circle").font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.leading)
                            .accessibilityIdentifier("rotation.note")
                    }
                    PlayShuffleButtons(play: { player.play(ts, startAt: 0, shuffle: false) },
                                       shuffle: { if !ts.isEmpty { player.play(ts, startAt: Int.random(in: 0..<ts.count), shuffle: true) } })
                        .disabled(ts.isEmpty)
                }
                .frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.bottom, 12)
                if ts.isEmpty { ContentUnavailableNote(title: "Not enough listening yet", text: "Rotation starts once you have played or favourited a few songs.") }
                ForEach(Array(ts.enumerated()), id: \.element.id) { i, t in
                    Button { player.play(ts, startAt: i, shuffle: false) } label: { TrackRow(track: t) }
                        .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 6)
                        .contextMenu {
                            TrackMenu(track: t)
                            Button { withAnimation { collections.removeFromRotation(t.id) } } label: { Label("Not in Rotation", systemImage: "hand.raised") }
                        }
                    Divider().padding(.leading, 76)
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(Rotation.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { player.addToQueue(ts.map(\.id)) } label: { Label("Add to Queue", systemImage: "text.append") }
                    Button { library.createPlaylist(Rotation.name, trackIds: ts.map(\.id)) } label: { Label("Save as Playlist", systemImage: "square.and.arrow.down") }
                    Button { collections.refresh(updateRotation: true) } label: { Label("Update Now", systemImage: "arrow.clockwise") }
                    if collections.hasRotationExclusions { Button { collections.allowAllInRotation() } label: { Label("Allow All Songs Again", systemImage: "hand.raised.slash") } }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Rotation actions").accessibilityIdentifier("rotation.menu")
            }
        }
    }
}
