import SwiftUI
import SeemlessCore

/// Account › Animated Artwork: saves moving covers and artist pictures on the iPhone and shows which ones there are.
struct MotionArtworkView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var motion: MotionArtworkService
    @State private var confirmDelete = false
    @AppStorage(Melt.pagesKey) private var meltsPages = true
    @AppStorage(Melt.playerKey) private var meltsPlayer = true

    var body: some View {
        let albums = library.index.albums.values.filter { motion.index.clip(album: $0.id.raw) != nil }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        ThemedList(grouped: true) {
            Section {
                VStack(spacing: 8) {
                    Text("\(motion.index.clips)").font(.largeTitle.weight(.bold)).accessibilityIdentifier("motion.count")
                    Text("saved, \(ByteCountFormatter.string(fromByteCount: Int64(motion.index.bytes), countStyle: .file))").font(.footnote).foregroundStyle(Theme.secondaryText)
                    Text("Some albums and artists have a moving cover on Apple Music. Seemless saves them on this iPhone, so they play without a connection.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.top, 4)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                if !library.settings.onlineDiscovery {
                    Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true }
                } else if let p = motion.progress {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) { Text("\(p.done) of \(p.total) looked at, \(p.found) saved").font(.footnote) }
                    Button("Stop") { motion.stop() }
                } else {
                    Button { motion.start() } label: { Label("Download Animated Artwork", systemImage: "arrow.down.circle") }.accessibilityIdentifier("motion.start")
                    if let r = motion.result { Text(r).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("motion.result") }
                }
            } footer: { Text("Only the album’s or artist’s name and number are sent. Each is searched once, whether something is found or not. This takes a while for a large library and goes on where it stopped whenever Seemless is open.") }
            Section {
                Toggle("Show Animated Artwork", isOn: $motion.isOn).accessibilityIdentifier("motion.on")
                Toggle("Download on Wi-Fi Only", isOn: $motion.wifiOnly)
                Picker("Space", selection: $motion.room) {
                    ForEach(MotionArtworkService.rooms, id: \.self) { Text($0 == 0 ? "No Limit" : $0 < 1_000 ? "\($0) MB" : "\($0 / 1_000) GB").tag($0) }
                }
            } footer: { Text("They move in the player, on album pages and on artist pages. They stand still with Battery Saver, Low Power Mode and Reduce Motion.") }
            Section {
                Toggle("On Pages", isOn: $meltsPages).accessibilityIdentifier("melt.pages")
                Toggle("Large Cover in the Player", isOn: $meltsPlayer).accessibilityIdentifier("melt.player")
            } header: { Text("Melting Artwork") } footer: { Text("The cover, moving or still, flows down behind the title and the buttons of a page. Off: it ends in a plain fade. In the player it fills the width of the screen; off, it is a framed picture.") }
            if !albums.isEmpty {
                Section {
                    ForEach(albums.prefix(200)) { a in
                        NavigationLink { AlbumDetailView(albumId: a.id) } label: {
                            HStack(spacing: 12) {
                                ArtworkImage(trackId: a.artworkTrackId, size: 46, corner: 6)
                                VStack(alignment: .leading, spacing: 2) { Text(a.title).lineLimit(1); Text(a.artist).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                            }
                        }
                    }
                } header: { Text("Albums That Move") }
            }
            if motion.index.clips > 0 {
                Section { Button("Delete Animated Artwork", role: .destructive) { confirmDelete = true } }
            }
        }
        .navigationTitle("Animated Artwork").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete the saved clips?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Animated Artwork", role: .destructive) { motion.deleteAll() }
        } message: { Text("Your songs and their still covers stay.") }
    }
}
