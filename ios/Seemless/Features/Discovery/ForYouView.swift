import SwiftUI
import SeemlessCore

/// For You: personalised mixes and suggestions, all from the user's own library and listening.
struct ForYouView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    @EnvironmentObject var artistInfo: ArtistInfoService

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !mixes.preferences.enabled {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Personalised mixes are off.").font(.headline)
                        Button("Turn On") { mixes.setEnabled(true) }.buttonStyle(.bordered)
                    }.padding(16)
                } else {
                    if let note = mixes.feed.note { Text(note).font(.subheadline).foregroundStyle(Theme.secondaryText).padding(16) }
                    ForEach(mixes.feed.mixes) { m in
                        NavigationLink { MixDetailView(mixId: m.id) } label: { MixRow(mix: m) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mix.\(m.id)")
                            .contextMenu { MixMenu(mix: m) }
                        Divider().padding(.leading, 96)
                    }
                    shelves
                    Text("Made on this iPhone from your library and listening history. Nothing is sent anywhere.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText).padding(16)
                }
            }
            .padding(.bottom, 16)
        }
        .background(Theme.background)
        .navigationTitle("For You")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { mixes.refresh() } label: { Label("Update Mixes", systemImage: "arrow.clockwise") }
                    if mixes.preferences.states.values.contains(where: \.removed) { Button { mixes.restoreRemoved() } label: { Label("Show Removed Mixes", systemImage: "eye") } }
                    if !mixes.preferences.excludedTrackIds.isEmpty || !mixes.preferences.excludedArtistKeys.isEmpty {
                        Button { mixes.clearExclusions() } label: { Label("Clear Exclusions", systemImage: "xmark.circle") }
                    }
                    Button(role: .destructive) { mixes.setEnabled(false) } label: { Label("Turn Off Mixes", systemImage: "power") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .onAppear { if mixes.feed.mixes.isEmpty && !mixes.computing { mixes.refresh() } }
    }

    @ViewBuilder private var shelves: some View {
        let f = mixes.feed
        if !f.continueListening.isEmpty {
            header("Continue Listening")
            trackShelf(f.continueListening.compactMap { library.track($0) })
        }
        if !f.recommendedAlbums.isEmpty {
            header("From Your Library")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(f.recommendedAlbums.compactMap { library.index.albums[$0] }) { a in
                        NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a).frame(width: 150) }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 16)
            }
        }
        if !f.discoveredArtists.isEmpty {
            header("Recently Discovered Artists")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(f.discoveredArtists.compactMap { library.index.artists[ArtistID($0)] }) { a in
                        NavigationLink { ArtistDetailView(artistId: a.id) } label: {
                            VStack(spacing: 6) {
                                ArtworkImage(trackId: a.artworkTrackId, size: 96, corner: 48)
                                Text(a.name).font(.caption).lineLimit(1).frame(width: 100)
                            }
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 16)
            }
        }
    }

    private func header(_ s: String) -> some View {
        Text(s).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 10)
    }

    private func trackShelf(_ ts: [Track]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(ts) { t in
                    Button { player.play(ts, startAt: ts.firstIndex(of: t) ?? 0, shuffle: false) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ArtworkImage(trackId: t.id, size: 120, corner: 8)
                            Text(t.title).font(.caption).lineLimit(1).frame(width: 120, alignment: .leading)
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 16)
        }
    }
}

/// A mix as a row: a mosaic of its artwork, name and what it is made of.
struct MixRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let mix: Mix
    var body: some View {
        HStack(spacing: 14) {
            MixArtwork(trackIds: mix.trackIds, size: 68)
            VStack(alignment: .leading, spacing: 3) {
                Text(mix.title).font(.headline).lineLimit(2)
                Text(mix.subtitle).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                Text("\(mix.trackIds.count) songs").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Up to four different artworks from the mix in a 2×2 grid.
struct MixArtwork: View {
    @EnvironmentObject var library: LibraryModel
    let trackIds: [UUID]
    let size: CGFloat
    var body: some View {
        let arts = Array(trackIds.compactMap { library.track($0) }.filter(\.hasArtwork).reduce(into: [UUID]()) { acc, t in
            if !acc.contains(where: { library.index.albumOfTrack[$0] == library.index.albumOfTrack[t.id] }) { acc.append(t.id) }
        }.prefix(4))
        Group {
            if arts.count >= 4 {
                let half = size / 2
                VStack(spacing: 0) {
                    HStack(spacing: 0) { ArtworkImage(trackId: arts[0], size: half, corner: 0); ArtworkImage(trackId: arts[1], size: half, corner: 0) }
                    HStack(spacing: 0) { ArtworkImage(trackId: arts[2], size: half, corner: 0); ArtworkImage(trackId: arts[3], size: half, corner: 0) }
                }
            } else {
                ArtworkImage(trackId: arts.first, size: size, corner: 0)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct MixMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    let mix: Mix
    var body: some View {
        let ts = mix.trackIds.compactMap { library.track($0) }
        Button { player.play(ts, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play") }
        Button { if !ts.isEmpty { player.play(ts, startAt: Int.random(in: 0..<ts.count), shuffle: true) } } label: { Label("Shuffle", systemImage: "shuffle") }
        Button { mixes.reshuffle(mix.id) } label: { Label("Refresh This Mix", systemImage: "arrow.triangle.2.circlepath") }
        Button { mixes.save(mix) } label: { Label("Save as Playlist", systemImage: "square.and.arrow.down") }
        Button(role: .destructive) { mixes.remove(mix.id) } label: { Label("Remove Mix", systemImage: "trash") }
    }
}

struct MixDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    let mixId: String
    @State private var renaming = false
    @State private var newName = ""
    @State private var saved = false

    var body: some View {
        if let m = mixes.feed.mixes.first(where: { $0.id == mixId }) {
            let ts = m.trackIds.compactMap { library.track($0) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 10) {
                        MixArtwork(trackIds: m.trackIds, size: 220).padding(.top, 8)
                        Text(m.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                        Text(m.subtitle).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        PlayShuffleButtons(play: { player.play(ts, startAt: 0, shuffle: false) },
                                           shuffle: { if !ts.isEmpty { player.play(ts, startAt: Int.random(in: 0..<ts.count), shuffle: true) } })
                    }
                    .frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.bottom, 12)
                    ForEach(ts) { t in
                        Button { player.play(ts, startAt: ts.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
                            .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 6)
                            .contextMenu {
                                TrackMenu(track: t)
                                Button { mixes.exclude(track: t.id) } label: { Label("Not in My Mixes", systemImage: "hand.raised") }
                                Button { mixes.exclude(artistKey: PrimaryArtist.key(PrimaryArtist(tracks: library.tracks).resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "")) } label: {
                                    Label("No Songs by \(t.displayArtist)", systemImage: "person.crop.circle.badge.xmark")
                                }
                            }
                        Divider().padding(.leading, 76)
                    }
                }.padding(.bottom, 24)
            }
            .background(Theme.background)
            .navigationTitle(m.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { newName = m.title; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button { mixes.reshuffle(m.id) } label: { Label("Refresh", systemImage: "arrow.triangle.2.circlepath") }
                        Button { mixes.save(m); saved = true } label: { Label("Save as Playlist", systemImage: "square.and.arrow.down") }
                        Button(role: .destructive) { mixes.remove(m.id) } label: { Label("Remove Mix", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .alert("Rename Mix", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") { mixes.rename(m.id, newName) }
                Button("Use Generated Name") { mixes.rename(m.id, nil) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Saved to Playlists", isPresented: $saved) { Button("OK") {} } message: { Text("“\(m.title)” is now a playlist and will not change.") }
        } else {
            ContentUnavailableNote(title: "Mix not available", text: "It may have been removed or no longer has enough songs.")
        }
    }
}
