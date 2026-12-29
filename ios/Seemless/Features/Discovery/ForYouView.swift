import SwiftUI
import SeemlessCore

/// For You: personalised mixes and suggestions, all from the user's own library and listening.
struct ForYouView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    @EnvironmentObject var collections: PersonalCollections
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                        ForEach(collections.shelf) { m in
                            NavigationLink { MixPage(id: m.id) } label: { MixCard(mix: m) }
                                .buttonStyle(.plain).accessibilityIdentifier("mix.\(m.id)").contextMenu { MixMenu(mix: m) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    putAway
                    shelves
                    Text("Made on this iPhone from your library and listening history. Only the Rotations look for songs you don’t have, by artist name.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText).padding(16)
                }
            }
            .padding(.bottom, 16)
        }
        .themedBackground()
        .navigationTitle("For You")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { mixes.refresh(); collections.refresh(updateRotation: true, remake: true) } label: { Label("Update Mixes", systemImage: "arrow.clockwise") }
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

    /// Mixes nobody opened for a while. They come back by themselves after two weeks, or now.
    @ViewBuilder private var putAway: some View {
        if !collections.resting.isEmpty {
            header("Put Away")
            Text("You did not open these for \(MixShelf.patience) days, so others took their place.").font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.bottom, 8)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(collections.resting) { m in
                        Button { withAnimation { collections.bringBack(m.id) } } label: {
                            HStack(spacing: 10) {
                                MixCover(m, size: 48, corner: 8).opacity(0.7)
                                VStack(alignment: .leading, spacing: 2) { Text(m.title).font(.subheadline.weight(.medium)).lineLimit(1); Text("Bring Back").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent) }
                            }
                            .padding(8).padding(.trailing, 6).background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain).accessibilityLabel("Bring back \(m.title)").accessibilityIdentifier("mix.back.\(m.id)")
                    }
                }.padding(.horizontal, 16)
            }
        }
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
                        NavigationLink { ArtistPage(artistId: a.id) } label: {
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

struct MixDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    @EnvironmentObject var collections: PersonalCollections
    let mixId: String
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        if let m = collections.mix(mixId) {
            let ts = m.trackIds.compactMap { library.track($0) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 10) {
                        MixCover(m, size: 230, corner: 18).shadow(color: .black.opacity(0.25), radius: 14, y: 8).padding(.top, 8)
                        Text(m.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                        Text(m.about).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        PlayShuffleButtons(play: { player.play(ts, startAt: 0, shuffle: false) },
                                           shuffle: { if !ts.isEmpty { player.play(ts, startAt: Int.random(in: 0..<ts.count), shuffle: true) } })
                        SaveMixButton(id: m.id)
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
            .themedBackground()
            .navigationTitle(m.title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { collections.opened(m.id) }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { newName = m.title; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button { collections.renew(m.id) } label: { Label("Update Now", systemImage: "arrow.clockwise") }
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
        } else {
            ContentUnavailableNote(title: "Mix not available", text: "It may have been removed or no longer has enough songs.")
        }
    }
}
