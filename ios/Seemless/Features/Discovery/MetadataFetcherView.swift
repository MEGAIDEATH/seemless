import SwiftUI
import SeemlessCore

/// The Metadata Fetcher as a sheet of its own.
struct MetadataFetcherSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: FetchTarget
    var body: some View {
        NavigationStack {
            MetadataFetcherView(target: target)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

/// Searches the catalogue for a song, an album or an artist. Opened for something in the library it
/// searches at once; the result the user picks can then be reviewed and saved.
struct MetadataFetcherView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var fetcher: MetadataFetcherService
    let target: FetchTarget
    @State private var kind = CatalogueItem.Kind.track
    @State private var name = ""
    @State private var artist = ""
    @State private var results: [CatalogueMatcher.Match]? = nil
    @State private var problem: String? = nil
    @State private var search: Task<Void, Never>? = nil
    @State private var prepared = false
    /// What the current results (or the running search) are for.
    @State private var searchedKind: CatalogueItem.Kind? = nil

    var body: some View {
        ThemedForm {
            if !library.settings.onlineMetadata {
                Section {
                    Text("The Metadata Fetcher needs Online Information.")
                    Button("Turn On Online Information") { library.settings.onlineMetadata = true; startIfTargeted() }
                }
            }
            if !fetcher.hasToken {
                Section {
                    NavigationLink("Set Up the Metadata Fetcher") { MetadataFetcherSettingsView() }
                } footer: { Text("Searches run on Apify with your own token.") }
            }
            Section {
                Picker("Search for", selection: $kind) {
                    Text("Song").tag(CatalogueItem.Kind.track); Text("Album").tag(CatalogueItem.Kind.album); Text("Artist").tag(CatalogueItem.Kind.artist)
                }
                .pickerStyle(.segmented)
                TextField(kind == .artist ? "Artist" : (kind == .album ? "Album" : "Song title"), text: $name).accessibilityIdentifier("fetcher.name")
                if kind != .artist { TextField("Artist", text: $artist).accessibilityIdentifier("fetcher.artist") }
                if search != nil {
                    HStack { ProgressView(); Text("Searching…").foregroundStyle(Theme.secondaryText); Spacer(); Button("Stop") { stop() } }
                } else {
                    Button("Search") { start() }.disabled(!canSearch).accessibilityIdentifier("fetcher.search")
                }
            }
            if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityIdentifier("fetcher.problem") } }
            if let results {
                Section("Results") {
                    if results.isEmpty { Text("Nothing was found.").foregroundStyle(Theme.secondaryText) }
                    ForEach(results) { m in
                        NavigationLink { CatalogueItemView(item: m.item, trackId: targetTrack?.id, albumId: targetAlbum?.id) } label: { row(m) }
                    }
                }
            }
        }
        .navigationTitle("Metadata Fetcher")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: kind) { new in if new != searchedKind { stop(); results = nil; problem = nil } }
        .onAppear { prepare() }
        .onChange(of: fetcher.hasToken) { on in if on { startIfTargeted() } }
    }

    private func row(_ m: CatalogueMatcher.Match) -> some View {
        let i = m.item
        let line: String = Self.line(i)
        let facts: [String] = i.kind == .artist ? [] : [i.year.map(String.init), i.durationMs.map(formatTime)].compactMap { $0 }
        return HStack(spacing: 12) {
            if i.kind != .artist { RemoteArtwork(url: i.artwork(pixels: 200), size: 52) }
            VStack(alignment: .leading, spacing: 2) {
                Text(i.name).lineLimit(2)
                Text(line).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.caption2).foregroundStyle(Theme.secondaryText) }
            }
            Spacer(minLength: 0)
            if m.confident { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent).accessibilityLabel("Good match") }
        }
        .accessibilityElement(children: .combine)
    }

    private static func line(_ i: CatalogueItem) -> String {
        var parts: [String?]
        switch i.kind {
        case .track: parts = [i.artist, i.album]
        case .album: parts = [i.artist]; if let n = i.trackCount { parts.append(n == 1 ? "1 song" : "\(n) songs") }
        case .artist: parts = [i.genre]
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private var targetTrack: Track? { if case .track(let id) = target { return library.track(id) } else { return nil } }
    private var targetAlbum: AlbumSummary? { if case .album(let id) = target { return library.index.albums[id] } else { return nil } }
    private var canSearch: Bool { fetcher.ready && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        switch target {
        case .search: return
        case .query(let t, let a): name = t; artist = a
        case .track: name = targetTrack?.title ?? ""; artist = targetTrack?.artist ?? ""
        case .album: kind = .album; name = targetAlbum?.title ?? ""; artist = targetAlbum?.artist ?? ""
        case .artist(let id): kind = .artist; name = library.index.artists[id]?.name ?? ""
        }
        startIfTargeted()
    }

    private func startIfTargeted() { if target != .search, canSearch, results == nil, search == nil { start() } }

    private func start() {
        stop(); problem = nil; results = nil
        let wanted = kind
        let title = name.trimmingCharacters(in: .whitespaces), by = artist.trimmingCharacters(in: .whitespaces)
        var known: Track?
        if let t = targetTrack, TextKey.title(t.title) == TextKey.title(title) { known = t }
        let local = known
        searchedKind = wanted
        search = Task { @MainActor in
            do {
                let found: [CatalogueItem]
                switch wanted {
                case .track: found = try await fetcher.songs(title: title, artist: by)
                case .album: found = try await fetcher.albums(title: title, artist: by)
                case .artist: found = try await fetcher.artists(title)
                }
                guard !Task.isCancelled else { return }
                results = CatalogueMatcher.rank(found, title: title, artist: by.isEmpty ? nil : by, album: local?.album, durationMs: local?.durationMs)
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            search = nil
        }
    }
    private func stop() { search?.cancel(); search = nil }
}

/// Everything the catalogue says about one entry, and where it can be saved. Only what was returned is
/// shown: a missing field has no row.
struct CatalogueItemView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var fetcher: MetadataFetcherService
    @EnvironmentObject var artistInfo: ArtistInfoService
    @Environment(\.openURL) private var openURL
    let item: CatalogueItem
    var trackId: UUID? = nil
    var albumId: AlbumID? = nil
    @State private var chosenTrack: UUID? = nil
    @State private var choosing = false
    @State private var comparing = false
    @State private var review: Review? = nil
    @State private var reviewingAlbum: AlbumSummary? = nil

    private struct Review: Identifiable { let id = UUID(); let track: Track; let metadata: ReconciledMetadata }

    var body: some View {
        ThemedForm {
            Section { header }
            if item.kind == .track { songSection; albumSection } else if item.kind == .album { albumSection }
            artistSection
            saveSection
            Section { EmptyView() } footer: { Text("From the Apple catalogue through the Metadata Fetcher. Pictures are shown here only and are not saved.") }
        }
        .navigationTitle(item.kind == .track ? "Song" : (item.kind == .album ? "Album" : "Artist"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $choosing) { SongPicker { ids in chosenTrack = ids.first } }
        .sheet(item: $review) { r in ApplyMetadataView(track: r.track, metadata: r.metadata) }
        .sheet(item: $reviewingAlbum) { a in AlbumMetadataReview(album: a, item: item) }
    }

    private var header: some View {
        VStack(spacing: 8) {
            if item.artworkURL != nil { RemoteArtwork(url: item.artwork(pixels: 600), size: 200) }
            Text(item.name).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            if item.kind != .artist, let a = item.artist { Text(a).foregroundStyle(Theme.accent).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity)
    }

    private var songSection: some View {
        Section("Song") {
            row("Released", item.releaseDay.map(Self.day))
            row("Genre", item.genre)
            row("Length", item.durationMs.map(formatTime))
            row("Track", item.trackNumber.map { n in item.trackCount.map { "\(n) of \($0)" } ?? "\(n)" })
            row("Disc", item.discNumber.map { n in item.discCount.map { "\(n) of \($0)" } ?? "\(n)" })
            row("Explicit", item.explicit.map { $0 ? "Yes" : "No" })
            row("Catalogue number", item.trackId.map(String.init))
            link("Open Song in Apple Music", item.trackURL)
        }
    }

    private var albumSection: some View {
        Section("Album") {
            if item.kind == .track { row("Title", item.album) }
            row("Album artist", item.albumArtist)
            if item.kind == .album {
                row("Released", item.releaseDay.map(Self.day))
                row("Genre", item.genre)
                row("Songs", item.trackCount.map(String.init))
                row("Discs", item.discCount.map(String.init))
                row("Explicit", item.explicit.map { $0 ? "Yes" : "No" })
                row("Copyright", item.copyright)
            }
            row("Catalogue number", item.albumId.map(String.init))
            link("Open Album in Apple Music", item.albumURL)
        }
    }

    @ViewBuilder private var artistSection: some View {
        let name = item.artist ?? item.name
        let local = library.localArtist(name) ?? library.index.artists.values.first { PrimaryArtist.sameLead($0.name, name) }
        Section("Artist") {
            if item.kind == .artist { row("Genre", item.genre) }
            row("Catalogue number", item.artistId.map(String.init))
            link("Open Artist in Apple Music", item.artistURL)
            if let local {
                let p = artistInfo.profile(local.id.raw)
                if let s = p?.summary {
                    Text(s.extract).font(.subheadline).lineLimit(5)
                    Text(s.attribution).font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                if let problem = artistInfo.problems[local.id.raw] { Text(problem).font(.caption).foregroundStyle(.orange) }
                if artistInfo.busy.contains(local.id.raw) { ProgressView() } else if p == nil {
                    Button("Download Information about \(local.name)") {
                        Task { await artistInfo.download(name: local.name, key: local.id.raw); if item.kind == .artist { artistInfo.attach(item, to: local.id.raw) } }
                    }
                } else if item.kind == .artist, p?.catalogueId != item.artistId {
                    Button("Save to \(local.name)") { artistInfo.attach(item, to: local.id.raw) }
                }
                NavigationLink("Show \(local.name) in Your Library") { ArtistDetailView(artistId: local.id) }
            } else if item.kind == .artist {
                Text("This artist is not in your library.").foregroundStyle(Theme.secondaryText)
            }
        }
    }

    @ViewBuilder private var saveSection: some View {
        if item.kind == .track {
            let matches = RecognitionMatcher.localMatches(title: item.name, artist: item.artist ?? "", in: library.tracks)
            let t = (chosenTrack ?? trackId).flatMap { library.track($0) } ?? (matches.count == 1 ? matches[0] : nil)
            Section("Save") {
                if let t {
                    TrackRow(track: t)
                    if comparing { HStack { ProgressView(); Text("Comparing sources…").foregroundStyle(Theme.secondaryText) } } else {
                        Button("Review and Save…") {
                            comparing = true
                            Task { @MainActor in let m = await fetcher.compare(item); comparing = false; review = Review(track: t, metadata: m) }
                        }
                        .accessibilityIdentifier("fetcher.review")
                    }
                }
                Button(t == nil ? "Choose a Song in Your Library…" : "Choose Another Song…") { choosing = true }
            }
        } else if item.kind == .album {
            let a = albumId.flatMap { library.index.albums[$0] } ?? library.localAlbum(item)
            Section("Save") {
                if let a { Button("Review and Save to “\(a.title)”…") { reviewingAlbum = a }.accessibilityIdentifier("fetcher.review") }
                else { Text("This album is not in your library.").foregroundStyle(Theme.secondaryText) }
            }
        }
    }

    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
        if let value { LabeledContent(label, value: value) }
    }
    @ViewBuilder private func link(_ label: String, _ address: String?) -> some View {
        if let u = address.flatMap(URL.init(string:)) { Button { openURL(u) } label: { Label(label, systemImage: "arrow.up.right.square") } }
    }

    /// The calendar day the catalogue gives, whatever the iPhone's time zone.
    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .long; f.timeStyle = .none; f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}

/// Reviews what a catalogue album would change in an album of the library, field by field.
struct AlbumMetadataReview: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var fetcher: MetadataFetcherService
    @Environment(\.dismiss) private var dismiss
    let album: AlbumSummary
    let item: CatalogueItem
    @State private var proposals: [AlbumProposal]? = nil
    @State private var fields: Set<TagField> = []
    @State private var includeEdited = false
    @State private var problem: String? = nil
    @State private var saving = false
    @State private var message: String? = nil

    private static func changedFields(_ all: [AlbumProposal]) -> [TagField] {
        let changed = Set(all.flatMap(\.changes).map(\.field))
        let order: [TagField] = [.album, .albumArtist, .genre, .year, .track, .disc]
        return order.filter { changed.contains($0) }
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                if let proposals {
                    let edited = proposals.reduce(0) { n, p in n + p.changes.filter(\.editedByUser).count }
                    Section {
                        ForEach(Self.changedFields(proposals), id: \.self) { f in fieldRow(f, proposals) }
                        if proposals.allSatisfy(\.changes.isEmpty) { Text("Your album already has this information.").foregroundStyle(Theme.secondaryText) }
                    }
                    if edited > 0 {
                        Section { Toggle("Also replace what I edited (\(edited))", isOn: $includeEdited) }
                    }
                    let missing = proposals.filter { $0.item == nil }
                    if !missing.isEmpty {
                        Section("Not found in the catalogue") { ForEach(missing) { Text($0.title).foregroundStyle(Theme.secondaryText) } }
                    }
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    HStack { ProgressView(); Text("Looking up the album's songs…").foregroundStyle(Theme.secondaryText) }
                }
            }
            .navigationTitle(album.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(proposals == nil || saving) }
            }
            .interactiveDismissDisabled(saving)
            .task { await load() }
            .alert("Album Info", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; dismiss() } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }

    private func fieldRow(_ f: TagField, _ all: [AlbumProposal]) -> some View {
        let changes = all.flatMap(\.changes).filter { $0.field == f }
        let values = Set(changes.map(\.proposed))
        let count = "\(changes.count) song\(changes.count == 1 ? "" : "s")"
        let text = values.count == 1 ? (values.first ?? "") : "Numbers from the catalogue"
        let now = Set(changes.map { $0.current ?? "empty" })
        let ticked = Binding<Bool>(get: { fields.contains(f) }, set: { on in
            if on { fields.insert(f) } else { fields.remove(f) }
        })
        return Toggle(isOn: ticked) {
            VStack(alignment: .leading, spacing: 2) {
                Text(RecognitionResultView.fieldName(f)).font(.caption).foregroundStyle(Theme.secondaryText)
                Text(text)
                Text(now.count == 1 ? "now: \(now.first ?? "") · \(count)" : count).font(.caption2).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    @MainActor private func load() async {
        guard proposals == nil else { return }
        do {
            let p = try await fetcher.albumProposals(item, tracks: library.index.tracks(album.trackIds))
            fields = Set(p.flatMap(\.changes).filter(\.selected).map(\.field))
            proposals = p
        } catch { problem = error.localizedDescription }
    }

    private func save() {
        guard let proposals else { return }
        saving = true
        Task { @MainActor in
            var written = 0, libraryOnly = 0, failed = 0
            for p in proposals {
                let ticked = p.changes.map { c -> MetadataApplication.Proposal in
                    var c = c
                    c.selected = fields.contains(c.field) && (includeEdited || !c.editedByUser)
                    return c
                }
                let info = p.item.map { CatalogueInfo($0) } ?? library.track(p.trackId)?.catalogue?.merging(album: item) ?? CatalogueInfo(item)
                do {
                    switch try library.save(ticked, catalogue: info, to: p.trackId) {
                    case .writtenToFile: written += 1
                    case .savedInLibraryOnly: libraryOnly += 1
                    case .nothingChanged: break
                    }
                } catch { failed += 1 }
                await Task.yield()
            }
            saving = false
            player.refreshNowPlayingInfo()
            var parts: [String] = []
            if written > 0 { parts.append("Saved into \(written) file\(written == 1 ? "" : "s").") }
            if libraryOnly > 0 { parts.append("Saved in Seemless's library only for \(libraryOnly) song\(libraryOnly == 1 ? "" : "s").") }
            if failed > 0 { parts.append("\(failed) song\(failed == 1 ? "" : "s") could not be saved.") }
            message = parts.isEmpty ? "The album's catalogue details were saved." : parts.joined(separator: " ")
        }
    }
}
