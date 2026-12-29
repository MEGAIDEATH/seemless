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
        if !collections.rotationEntries.isEmpty {
            HStack(spacing: 14) {
                RotationArtwork(tracks: collections.rotation, size: 84, corner: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text("MADE FOR YOU").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                    Text(Rotation.name).font(.title3.weight(.bold))
                    Text("Similar artists, one mood, one tempo. With songs you don’t have yet.").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(12)
            .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rotation, \(collections.rotationEntries.count) songs")
        }
    }
}

struct RotationView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var preview = PreviewPlayer.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections
    @State private var shown: CatalogueItem?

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

    private func counts(_ all: Int, _ missing: Int) -> String {
        [missing == 0 ? "\(all) songs" : "\(all) songs, \(missing) not in your library",
         collections.rotationUpdatedAt.map { "updated \($0.formatted(.relative(presentation: .named)))" }].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let ts = collections.rotation, entries = collections.rotationEntries
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 10) {
                    RotationArtwork(tracks: ts, size: 230, corner: 18).shadow(color: .black.opacity(0.25), radius: 14, y: 8).padding(.top, 8)
                    Text(Rotation.name).font(.title.weight(.bold))
                    Text("Chosen by three things only: artists similar to those you listen to, the same genre and a matching tempo.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    Text(counts(entries.count, entries.count - ts.count)).multilineTextAlignment(.center)
                        .font(.caption).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("rotation.count")
                    if !collections.rotationGenres.isEmpty { genreMenu }
                    if let n = collections.rotationNote, !collections.searching {
                        Label(n, systemImage: "info.circle").font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.leading)
                            .accessibilityIdentifier("rotation.note")
                    }
                    PlayShuffleButtons(play: { player.play(ts, startAt: 0, shuffle: false) },
                                       shuffle: { if !ts.isEmpty { player.play(ts, startAt: Int.random(in: 0..<ts.count), shuffle: true) } })
                        .disabled(ts.isEmpty)
                }
                .frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.bottom, 12)
                missingLink
                if !library.settings.onlineDiscovery { DiscoveryPermission() }
                if collections.searching {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for songs by similar artists and measuring their tempo…").font(.footnote).foregroundStyle(Theme.secondaryText) }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                }
                if entries.isEmpty { ContentUnavailableNote(title: "Not enough listening yet", text: "Rotation starts once you have listened to a few songs.") }
                ForEach(entries) { e in
                    switch e {
                    case .song(let t): song(t, ts)
                    case .missing(let m): MissingSongRow(item: m.item, line: [m.reason, m.bpm.map { "\(Int($0.rounded())) BPM" }].compactMap { $0 }.joined(separator: " · ")) { shown = m.item }
                        .padding(.horizontal, 16).padding(.vertical, 6)
                    }
                    Divider().padding(.leading, 76)
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(Rotation.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        .previewProblems()
        .onDisappear { preview.end(resume: true) }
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

    private func song(_ t: Track, _ ts: [Track]) -> some View {
        Button { player.play(ts, startAt: ts.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
            .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 6)
            .contextMenu {
                TrackMenu(track: t)
                Button { withAnimation { collections.removeFromRotation(t.id) } } label: { Label("Not in Rotation", systemImage: "hand.raised") }
            }
    }

    @ViewBuilder private var missingLink: some View {
        let left = collections.wanted.filter { $0.foundOn == nil }.count, here = collections.wanted.count - left
        if !collections.wanted.isEmpty {
            NavigationLink { MissingSongsView() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down").font(.title3).foregroundStyle(Theme.accent).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Missing Songs").font(.headline)
                        Text(here == 0 ? "\(left) to get" : "\(left) to get, \(here) added since").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                }
                .padding(14)
                .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain).padding(.horizontal, 16).padding(.bottom, 10)
            .accessibilityIdentifier("rotation.missing")
        }
    }
}

/// A song that is not in the library: tapping plays Apple's 30-second preview.
struct MissingSongRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var preview = PreviewPlayer.shared
    @EnvironmentObject var collections: PersonalCollections
    let item: CatalogueItem
    let line: String
    let details: () -> Void

    var body: some View {
        let on = preview.current == item.id
        HStack(spacing: 6) {
            Button { preview.toggle(item) } label: {
                HStack(spacing: 12) {
                    RemoteArtwork(url: item.artwork(pixels: 200), size: 48, corner: 6)
                        .overlay { PreviewMark(on: on, loading: on && preview.loading, progress: on ? preview.progress : 0, size: 26) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1).foregroundStyle(on ? Theme.accent : .primary)
                        Text(item.artist ?? "").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        HStack(spacing: 4) { Image(systemName: "icloud.slash"); Text(line.isEmpty ? "Not in your library" : line) }.font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                            .accessibilityElement(children: .ignore).accessibilityLabel("Not in your library. \(line)")
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityHint(on ? "Stops the preview" : "Plays a 30-second preview")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("missing.\(item.name)")
            Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 32, height: 44).contentShape(Rectangle()) }
                .tint(Theme.secondaryText).accessibilityLabel("Actions for \(item.name)")
        }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        CatalogueMenu(item: item, details: details)
        Button { withAnimation { collections.refuse(item) } } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
    }
}

/// Play, or how far the preview is, on a dark disc.
struct PreviewMark: View {
    let on: Bool, loading: Bool, progress: Double
    var size: CGFloat = 30
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.55))
            if on && !loading { Circle().trim(from: 0, to: progress).stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)).padding(1.5) }
            if loading { ProgressView().controlSize(.mini).tint(.white) }
            else { Image(systemName: on ? "stop.fill" : "play.fill").font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(.white) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Says why a preview did not play.
    func previewProblems() -> some View { modifier(PreviewProblems()) }
}
private struct PreviewProblems: ViewModifier {
    @ObservedObject private var preview = PreviewPlayer.shared
    func body(content: Content) -> some View {
        content.alert("Preview", isPresented: Binding(get: { preview.problem != nil }, set: { if !$0 { preview.problem = nil } })) { Button("OK") {} } message: { Text(preview.problem ?? "") }
    }
}

/// Every song that was missing in Rotation: what is still to get, and what has arrived in the library since.
struct MissingSongsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections
    @State private var shown: CatalogueItem?
    @State private var table: ShareItem?

    var body: some View {
        let left = collections.wanted.filter { $0.foundOn == nil }, here = collections.wanted.filter { $0.foundOn != nil }
        ThemedList(grouped: true) {
            Section {
                if left.isEmpty { Text("Nothing is missing.").foregroundStyle(Theme.secondaryText) }
                ForEach(left) { w in
                    MissingSongRow(item: w.item, line: [w.item.album, "since \(day(w.addedOn))"].compactMap { $0 }.joined(separator: " · ")) { shown = w.item }
                        .swipeActions { Button(role: .destructive) { collections.refuse(w.item) } label: { Label("Not Interested", systemImage: "hand.thumbsdown") } }
                }
            } header: { Text("To Get") } footer: { Text("Songs Rotation suggested that are not in your library. Import one, and it moves to the list below and plays in Rotation by itself.") }
            if !here.isEmpty {
                Section {
                    ForEach(here) { w in
                        if let t = collections.track(for: w.item) {
                            Button { player.play([t], startAt: 0, shuffle: false) } label: { TrackRow(track: t) }.buttonStyle(.plain)
                        }
                    }
                } header: {
                    HStack { Text("In Your Library Now"); Spacer(); Button("Clear") { collections.clearFound() }.font(.footnote) }
                }
            }
        }
        .navigationTitle("Missing Songs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { AppleMusicLinks.copy(AppleMusicLinkList.text(left.map(\.item))) } label: { Label("Copy Apple Music Links", systemImage: "link") }
                    Button { export(left.map(\.item)) } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis.circle") }
                .disabled(left.isEmpty)
                .accessibilityLabel("Missing songs actions").accessibilityIdentifier("missing.menu")
            }
        }
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        .sheet(item: $table) { ShareSheet(items: [$0.url]) }
        .previewProblems()
    }

    private func day(_ n: Int) -> String {
        let d = LocalDate(epochDay: n)
        return Calendar.current.date(from: DateComponents(year: d.year, month: d.month, day: d.day))?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    private func export(_ l: [CatalogueItem]) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Missing songs - Apple Music links.csv")
        do { try AppleMusicLinkList.csv(l) { _ in .none }.write(to: u, options: .atomic); table = ShareItem(url: u) }
        catch { library.notice = "The list could not be written. \(error.localizedDescription)" }
    }
}
