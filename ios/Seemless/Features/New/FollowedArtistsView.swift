import SwiftUI
import SeemlessCore

/// The followed artists as a wall of posters. In front stands whoever released something last; every poster says what
/// is new from the artist, or how many of their songs are here.
struct FollowedArtistsView: View {
    enum Order: String, CaseIterable { case news = "Newest Release", name = "Name", songs = "Songs in Library" }
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var service: NewMusicService
    @AppStorage("followed.order") private var order = Order.news
    @State private var missing = false

    private struct Poster: Identifiable {
        let artist: FollowedArtist, update: FollowingFeed.Update?, songs: Int
        var id: String { artist.key }
    }

    private var posters: [Poster] {
        let updates = Dictionary(service.following.updates.map { ($0.artist.key, $0) }, uniquingKeysWith: { a, _ in a })
        let l = library.store.followedArtists.map { Poster(artist: $0, update: updates[$0.key], songs: library.index.artists[ArtistID($0.key)]?.trackIds.count ?? 0) }
        return l.sorted { a, b in
            switch order {
            case .news: let x = a.update?.newest ?? .distantPast, y = b.update?.newest ?? .distantPast; if x != y { return x > y }
            case .songs: if a.songs != b.songs { return a.songs > b.songs }
            case .name: break
            }
            return a.artist.name.localizedCaseInsensitiveCompare(b.artist.name) == .orderedAscending
        }
    }

    var body: some View {
        let all = posters, front = order == .news ? all.first : nil, rest = front == nil ? all : Array(all.dropFirst())
        ScrollView {
            VStack(spacing: 14) {
                if all.isEmpty { empty }
                else {
                    if let front { poster(front, height: 340, wide: true).padding(.horizontal, 16) }
                    actions(all.count)
                    // two columns, the second a little lower, like posters on a wall
                    HStack(alignment: .top, spacing: 14) {
                        column(rest.enumerated().filter { $0.offset % 2 == 0 }.map(\.element), tall: true)
                        column(rest.enumerated().filter { $0.offset % 2 == 1 }.map(\.element), tall: false)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 8).padding(.bottom, 28)
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: all.map(\.id))
        }
        .themedBackground()
        .navigationTitle("Followed Artists")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Sort By", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                .accessibilityLabel("Sort Artists").accessibilityIdentifier("followed.sort")
            }
        }
        .sheet(isPresented: $missing) { FollowedMissingView() }
    }

    private func actions(_ n: Int) -> some View {
        Button { missing = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "tablecells").font(.title3).foregroundStyle(Theme.accent).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Songs You Don’t Have").font(.headline)
                    Text("From your \(n) followed artist\(n == 1 ? "" : "s"), as a CSV table").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(14).background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous)).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain).padding(.horizontal, 16).accessibilityIdentifier("followed.missing")
    }

    private func column(_ l: [Poster], tall: Bool) -> some View {
        LazyVStack(spacing: 14) {
            // the heights take turns, so the edges never line up
            ForEach(Array(l.enumerated()), id: \.element.id) { i, p in poster(p, height: (i % 2 == 0) == tall ? 236 : 188, wide: false) }
        }
        .frame(maxWidth: .infinity)
    }

    private func line(_ p: Poster) -> String {
        if let r = p.update?.releases.first, let d = p.update?.newest { return "\(r.item.name) · \(d.formatted(.relative(presentation: .named)))" }
        return p.songs == 0 ? "None of their songs here yet" : "\(p.songs) song\(p.songs == 1 ? "" : "s") in your library"
    }

    private func poster(_ p: Poster, height: CGFloat, wide: Bool) -> some View {
        let f = p.artist, new = p.update?.hasNew == true
        return ArtistLink(artist: OnlineArtist(name: f.name, catalogueId: f.catalogueId)) {
            GeometryReader { g in
                ArtistAvatar(name: f.name, catalogueId: f.catalogueId, size: max(g.size.width, height), corner: 0)
                    .frame(width: g.size.width, height: height).clipped()
            }
            .frame(height: height)
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    if new { NewMark() }
                    Text(f.name).font(wide ? .largeTitle.weight(.heavy) : .headline.weight(.bold)).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                    Text(line(p)).font(wide ? .subheadline : .caption).foregroundStyle(.white.opacity(0.85)).lineLimit(wide ? 2 : 1).multilineTextAlignment(.leading)
                }
                .foregroundStyle(.white).padding(wide ? 18 : 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: wide ? 26 : 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: wide ? 26 : 20, style: .continuous).strokeBorder(new ? Theme.accent : .white.opacity(0.12), lineWidth: new ? 2.5 : 1) }
            .shadow(color: new ? Theme.accent.opacity(0.45) : .black.opacity(0.18), radius: new ? 12 : 7, y: 4)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(f.name), \(new ? "new: " : "")\(line(p))")
        }
        .accessibilityIdentifier("followed.\(f.name)")
        .overlay(alignment: .topTrailing) {
            FollowButton(name: f.name).tint(.white).frame(width: 36, height: 36).background(Circle().fill(.black.opacity(0.4))).padding(8)
        }
        .contextMenu { Button(role: .destructive) { library.setFollowing(f.name, false) } label: { Label("Unfollow", systemImage: "star.slash") } }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "star.circle").font(.system(size: 52)).foregroundStyle(Theme.accent)
            Text("Nobody Here Yet").font(.title2.weight(.bold))
            Text("Follow artists from their page or from New. Their releases appear in Following, and they count more in your recommendations.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .padding(32).frame(maxWidth: .infinity)
    }
}

/// Every song of the followed artists that is not in the library, as a table with Apple Music links. Only artist names
/// and the numbers of their releases are sent to Apple's catalogue.
struct FollowedMissingView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var news: NewMusicService
    @Environment(\.dismiss) private var dismiss
    @State private var left = Set<String>()
    @State private var found: [String: [CatalogueItem]] = [:]
    @State private var failed: [String: String] = [:]
    @State private var now: String?
    @State private var work: Task<Void, Never>?
    @State private var table: ShareItem?
    @State private var copied = false

    var body: some View {
        let all = library.store.followedArtists.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let chosen = all.filter { !left.contains($0.key) }, songs = songs(of: chosen), open = chosen.filter { found[$0.key] == nil }
        NavigationStack {
            ThemedList(grouped: true) {
                if !library.settings.onlineDiscovery {
                    Section { Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true } } footer: { Text("The songs are looked up in Apple’s catalogue. Only the names of the artists are sent.") }
                } else {
                    Section {
                        ForEach(all) { row($0) }
                    } header: {
                        HStack {
                            Text("\(chosen.count) of \(all.count) artists"); Spacer()
                            Button(chosen.isEmpty ? "Select All" : "Select None") { left = chosen.isEmpty ? [] : Set(all.map(\.key)) }.font(.footnote)
                        }
                    } footer: { Text("A song that is on a single and on an album is listed once. Apple’s catalogue lists at most the newest 200 releases of an artist.") }
                }
            }
            .navigationTitle("Songs You Don’t Have").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) { if library.settings.onlineDiscovery { bottom(chosen, songs, open) } }
        }
        .onDisappear { work?.cancel() }
        .onChange(of: songs.count) { _ in copied = false }
        .sheet(item: $table) { ShareSheet(items: [$0.url]) }
    }

    private func row(_ f: FollowedArtist) -> some View {
        let on = !left.contains(f.key)
        return Button { if on { left.insert(f.key) } else { left.remove(f.key) } } label: {
            HStack(spacing: 12) {
                ArtistAvatar(name: f.name, catalogueId: f.catalogueId, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.name).lineLimit(1)
                    if let p = failed[f.key] { Text(p).font(.footnote).foregroundStyle(.orange).lineLimit(2) }
                    else if let n = found[f.key]?.count { Text(n == 0 ? "You have every song" : "\(n) songs you don’t have").font(.footnote).foregroundStyle(Theme.secondaryText) }
                }
                Spacer(minLength: 4)
                if now == f.key { ProgressView() } else { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Theme.accent : Theme.secondaryText) }
            }
            .contentShape(Rectangle()).accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func bottom(_ chosen: [FollowedArtist], _ songs: [CatalogueItem], _ open: [FollowedArtist]) -> some View {
        VStack(spacing: 8) {
            if now != nil {
                ProgressView(value: Double(chosen.count - open.count), total: Double(max(chosen.count, 1))) { Text("Reading artist \(min(chosen.count - open.count + 1, chosen.count)) of \(chosen.count), \(songs.count) songs so far…").font(.footnote) }
                Button("Stop") { work?.cancel(); now = nil }.font(.subheadline)
            } else if !open.isEmpty {
                Button { read(open) } label: { Text(songs.isEmpty ? "Find the Songs" : "Find the Songs of \(open.count) More").frame(maxWidth: .infinity, minHeight: 36) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("followed.find")
            }
            if now == nil, !songs.isEmpty {
                Text("\(songs.count) songs you don’t have").font(.footnote).foregroundStyle(Theme.secondaryText)
                HStack(spacing: 12) {
                    Button { AppleMusicLinks.copy(AppleMusicLinkList.text(songs)); copied = true } label: { Label(copied ? "Copied" : "Copy Links", systemImage: copied ? "checkmark" : "link").frame(maxWidth: .infinity, minHeight: 36) }
                        .buttonStyle(.bordered)
                    Button { export(songs) } label: { Label("Export CSV", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 36) }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("followed.export")
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .disabled(chosen.isEmpty)
        .padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }

    private func songs(of l: [FollowedArtist]) -> [CatalogueItem] {
        // a song two followed artists made together is listed once
        var seen = Set<String>()
        return l.flatMap { found[$0.key] ?? [] }.filter { seen.insert($0.id).inserted }
    }

    /// One artist after the other; what was read stays when one fails or the user stops.
    private func read(_ l: [FollowedArtist]) {
        work?.cancel()
        let owned = news.owned
        work = Task { @MainActor in
            defer { if !Task.isCancelled { now = nil } }
            let c = Catalogue.shared
            for f in l {
                now = f.key; failed[f.key] = nil
                do {
                    var id = f.catalogueId
                    if id == nil { id = try await c.artists.identifier(f.name) }
                    guard let id else { failed[f.key] = "Apple’s catalogue does not know this name."; continue }
                    let d = try await c.discographies.discography(id, name: f.name)
                    // releases that are here completely need no reading
                    let wanted = d.releases.filter { AppleMusicLinkList.Presence(have: owned.songCount($0), total: $0.trackCount) != .whole }
                    let songs = try await c.albums.songs(of: wanted)
                    try Task.checkCancellation()
                    found[f.key] = AppleMusicLinkList.missing(songs, by: f.name) { owned.song($0) != nil }
                } catch {
                    if Task.isCancelled { return }
                    failed[f.key] = error.localizedDescription
                }
            }
        }
    }

    private func export(_ l: [CatalogueItem]) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Songs not in my library - followed artists.csv")
        do { try AppleMusicLinkList.csv(l) { _ in .none }.write(to: u, options: .atomic); table = ShareItem(url: u) }
        catch { library.notice = "The table could not be written. \(error.localizedDescription)" }
    }
}
