import SwiftUI
import SeemlessCore

/// The expandable "About" part of an artist page: information downloaded from MusicBrainz and
/// Wikipedia (kept on the device), with sources, and artists of the same genres in the library.
struct ArtistAboutSection: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var info: ArtistInfoService
    @Environment(\.openURL) private var openURL
    let artist: ArtistSummary
    @State private var expanded = false
    @State private var showDiscography = false

    var body: some View {
        let key = artist.id.raw
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("About").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if info.busy.contains(key) { ProgressView() }
                Menu {
                    Button { Task { await info.download(name: artist.name, key: key) } } label: {
                        Label(info.profile(key) == nil ? "Download Artist Information" : "Refresh Artist Information", systemImage: "arrow.down.circle")
                    }
                    if info.profile(key) != nil { Button(role: .destructive) { info.clear(key) } label: { Label("Clear Cached Information", systemImage: "trash") } }
                    Button { library.pendingFetch = .artist(artist.id) } label: { Label("Fetch Metadata…", systemImage: "text.magnifyingglass") }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Artist information options")
            }
            if let problem = info.problems[key] { Text(problem).font(.caption).foregroundStyle(.orange) }
            if let p = info.profile(key) {
                profile(p)
            } else if library.settings.onlineMetadata {
                Button { Task { await info.download(name: artist.name, key: key) } } label: { Label("Download Artist Information", systemImage: "arrow.down.circle") }
                    .buttonStyle(.bordered).disabled(info.busy.contains(key))
                Text("From MusicBrainz and Wikipedia. Only the artist's name is sent; the information is kept on this iPhone for offline use.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            } else {
                Text("Turn on Online Information in Settings › Discovery to download a biography, members, genres and discography for this artist.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            let similar = info.store.similarInLibrary(to: key, libraryKeys: Set(library.index.artists.keys.map(\.raw)))
            if !similar.isEmpty {
                Text("Similar Artists in Your Library").font(.subheadline.weight(.semibold)).padding(.top, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(similar.compactMap { library.index.artists[ArtistID($0)] }) { a in
                            NavigationLink { ArtistDetailView(artistId: a.id) } label: {
                                VStack(spacing: 4) {
                                    ArtworkImage(trackId: a.artworkTrackId, size: 72, corner: 36)
                                    Text(a.name).font(.caption).lineLimit(1).frame(width: 80)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Text("Shares genres listed on MusicBrainz.").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 16).padding(.top, 18)
        .task(id: key) { await info.pageOpened(name: artist.name, key: key) }
    }

    @ViewBuilder private func profile(_ p: ArtistProfile) -> some View {
        if p.uncertain {
            Label("MusicBrainz matched this name loosely: this may be a different artist called \(p.name).", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
        let facts = [p.type, p.area ?? p.country, p.activeYears].compactMap { $0 }
        if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText) }
        if !p.genres.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(p.genres, id: \.self) { Pill(text: $0.capitalized, color: Theme.accent) } }
            }
        }
        if let s = p.summary {
            Text(s.extract).font(.subheadline).lineLimit(expanded ? nil : 4)
            Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }.font(.footnote)
            Button { if let u = URL(string: s.url) { openURL(u) } } label: { Text("\(s.attribution) — \(s.title)").font(.caption2) }
                .foregroundStyle(Theme.secondaryText)
        }
        if expanded {
            if !p.members.isEmpty { list("Members", p.members.map { $0.name + ($0.begin.map { " (since \($0.prefix(4)))" } ?? "") }) }
            if !p.formerMembers.isEmpty { list("Former Members", p.formerMembers.map { m in m.name + (m.begin.map { " (\($0.prefix(4))" } ?? " (") + "–" + (m.end.map { "\($0.prefix(4)))" } ?? ")") }) }
            if !p.links.isEmpty {
                Text("Links").font(.subheadline.weight(.semibold))
                ForEach(p.links, id: \.url) { l in Button { if let u = URL(string: l.url) { openURL(u) } } label: { Label(l.kind, systemImage: "link") }.font(.subheadline) }
            }
        }
        if !p.discography.isEmpty {
            DisclosureGroup("Discography (\(p.discography.count))", isExpanded: $showDiscography) {
                ForEach(Array(p.discography.enumerated()), id: \.offset) { _, r in
                    let owned = library.index.albums.values.contains { $0.artistId == artist.id && TextKey.fold($0.title) == TextKey.fold(r.title) }
                    HStack {
                        Text(r.title).lineLimit(1)
                        if owned { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("In your library") }
                        Spacer()
                        Text([r.year.map(String.init), r.type].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .font(.subheadline)
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        if let u = p.catalogueURL.flatMap(URL.init(string:)) { Button { openURL(u) } label: { Label("Apple Music", systemImage: "arrow.up.right.square") }.font(.footnote) }
        Text("Sources: \(p.sources.joined(separator: ", ")) · downloaded \(p.fetchedAt.formatted(date: .abbreviated, time: .omitted))")
            .font(.caption2).foregroundStyle(Theme.secondaryText)
    }

    private func list(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(items, id: \.self) { Text($0).font(.subheadline) }
        }
    }
}
