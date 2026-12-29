import SwiftUI
import SeemlessCore

/// The expandable "About" part of an artist page: information downloaded from MusicBrainz and
/// Wikipedia (kept on the device), with sources.
struct ArtistAboutSection: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var info: ArtistInfoService
    @Environment(\.openURL) private var openURL
    let name: String
    let key: String
    /// In the library; nil on the profile of an artist who is not.
    var local: ArtistID? = nil
    /// Apple's own text about the artist, where the Apple Music API gave one.
    var notes: String? = nil
    /// "12 songs · 2 albums · 40 plays", and the genres of the user's own songs; empty on the profile of an artist.
    var counts: String? = nil
    var genres: [String] = []
    init(artist: ArtistSummary, tracks: [Track]) {
        name = artist.name; key = artist.id.raw; local = artist.id
        let plays = tracks.reduce(0) { $0 + $1.playCount }, songs = tracks.count, albums = artist.albumIds.count
        var parts = ["\(songs) song\(songs == 1 ? "" : "s")", "\(albums) album\(albums == 1 ? "" : "s")"]
        if plays > 0 { parts.append("\(plays) play\(plays == 1 ? "" : "s")") }
        counts = parts.joined(separator: " · ")
        genres = Array(Set(tracks.compactMap(\.genre)).sorted().prefix(3))
    }
    init(name: String, key: String, notes: String?) { self.name = name; self.key = key; self.notes = notes }
    @State private var expanded = false
    @State private var showDiscography = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("About").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if info.busy.contains(key) { ProgressView() }
                Menu {
                    Button { Task { await info.download(name: name, key: key) } } label: {
                        Label(info.profile(key) == nil ? "Download Artist Information" : "Refresh Artist Information", systemImage: "arrow.down.circle")
                    }
                    if info.profile(key) != nil { Button(role: .destructive) { info.clear(key) } label: { Label("Clear Cached Information", systemImage: "trash") } }
                    if let local { Button { library.pendingFetch = .artist(local) } label: { Label("Fetch Metadata…", systemImage: "text.magnifyingglass") } }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Artist information options")
            }
            if let counts { Text(counts).font(.subheadline.weight(.semibold)).accessibilityIdentifier("artist.counts") }
            if !genres.isEmpty, info.profile(key)?.genres.isEmpty != false { Text(genres.joined(separator: ", ")).font(.subheadline).foregroundStyle(Theme.secondaryText) }
            if let notes {
                Text(notes).font(.subheadline).lineLimit(expanded ? nil : 5)
                Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }.font(.footnote)
                Text("From Apple Music").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            if let problem = info.problems[key] { Text(problem).font(.caption).foregroundStyle(.orange) }
            if let p = info.profile(key) {
                profile(p)
            } else if library.settings.onlineMetadata {
                Button { Task { await info.download(name: name, key: key) } } label: { Label("Download Artist Information", systemImage: "arrow.down.circle") }
                    .buttonStyle(.bordered).disabled(info.busy.contains(key))
                Text("From MusicBrainz and Wikipedia. Only the artist's name is sent; the information is kept on this iPhone for offline use.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            } else {
                Text("Turn on Online Information in Settings › Discovery to download a biography, members, genres and discography for this artist.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 16).padding(.top, 18)
        .task(id: key) { await info.pageOpened(name: name, key: key) }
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
        if notes == nil, let s = p.summary {
            Text(s.extract).font(.subheadline).lineLimit(expanded ? nil : 4)
            Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }.font(.footnote)
            Button { if let u = URL(string: s.url) { openURL(u) } } label: { Text("\(s.attribution) — \(s.title)").font(.caption2) }
                .foregroundStyle(Theme.secondaryText)
        }
        if expanded {
            if !p.members.isEmpty { list("Members", p.members.map { $0.name + ($0.begin.map { " (since \($0.prefix(4)))" } ?? "") }) }
            if !p.formerMembers.isEmpty { list("Former Members", p.formerMembers.map { m in m.name + (m.begin.map { " (\($0.prefix(4))" } ?? " (") + "–" + (m.end.map { "\($0.prefix(4)))" } ?? ")") }) }
            let links = p.links.filter { AppleMusicLinkList.tidy($0.url) == nil }
            if !links.isEmpty {
                Text("Links").font(.subheadline.weight(.semibold))
                ForEach(links, id: \.url) { l in Button { if let u = URL(string: l.url) { openURL(u) } } label: { Label(l.kind, systemImage: "link") }.font(.subheadline) }
            }
        }
        if !p.discography.isEmpty {
            DisclosureGroup("Discography (\(p.discography.count))", isExpanded: $showDiscography) {
                ForEach(Array(p.discography.enumerated()), id: \.offset) { _, r in
                    let owned = library.index.albums.values.contains { $0.artistId.raw == key && TextKey.fold($0.title) == TextKey.fold(r.title) }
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
        if let u = AppleMusicLinkList.tidy(p.catalogueURL) { Button { AppleMusicLinks.copy(u) } label: { Label("Copy Apple Music Link", systemImage: "link") }.font(.footnote) }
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
