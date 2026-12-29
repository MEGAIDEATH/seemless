import SwiftUI
import SeemlessCore

/// A Seemless file someone shared: what it is, what of it is in this library, and what importing would do.
/// Nothing changes until Import is tapped, and nothing here is ever replaced or deleted.
struct ShareImportView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var plan: ShareImportPlan?
    @State private var images: [String: UIImage] = [:]
    @State private var problem: String?
    @State private var addMusic = true
    @State private var fillInformation = false
    @State private var makePlaylist = false
    @State private var follow = false
    @State private var working = false
    @State private var result: ShareImportResult?
    @State private var artistKept: Bool?
    @State private var choosingFiles = false

    private var finished: Bool { result != nil || artistKept != nil }

    var body: some View {
        NavigationStack {
            Group {
                if let problem { ContentUnavailableNote(title: "Cannot Import", text: problem) }
                else if let plan { page(plan) }
                else { ProgressView("Reading the file…") }
            }
            .navigationTitle(finished ? "Imported" : plan.map { "Shared \($0.manifest.kind.label)" } ?? "Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finished || plan.map { !canImport($0) } ?? false ? "Done" : "Cancel") { dismiss() }.disabled(working)
                }
                if !finished, let plan, canImport(plan) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import") { run(plan) }.disabled(working || !willDoAnything(plan)).accessibilityIdentifier("import.confirm")
                    }
                }
            }
        }
        .interactiveDismissDisabled(working)
        .task {
            library.inspectShare(url) { r in
                switch r {
                case .success(let p):
                    plan = p; makePlaylist = p.manifest.kind == .playlist
                    Task { images = await ShareCard.load(cover: p.cover, pictures: p.pictures) }
                case .failure(let e): problem = e.localizedDescription
                }
            }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r, let plan, let done = result else { return }
            library.importFiles(urls) { _ in result?.stillMissing = library.rematch(plan, into: done.playlist?.id) }
        }
    }

    /// Recaps and statistics are only looked at: another person's figures never become part of one's own.
    private func canImport(_ p: ShareImportPlan) -> Bool { p.manifest.kind != .recap && p.manifest.kind != .statistics }
    private func willDoAnything(_ p: ShareImportPlan) -> Bool {
        p.manifest.kind == .artist || makePlaylist || fillInformation || (addMusic && !p.missingWithAudio.isEmpty)
    }

    private func page(_ plan: ShareImportPlan) -> some View {
        let m = plan.manifest
        let missing = result?.stillMissing ?? plan.missing
        return ThemedList(grouped: true) {
            Section {
                ShareCardPreview(card: ShareCard(manifest: m, images: images), height: m.figures == nil ? 260 : 340)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if finished { outcome } else { choices(plan) }
            if let f = m.figures { figures(f) }
            if let a = m.artist?.profile { artist(a) }
            if !missing.isEmpty {
                Section {
                    ForEach(missing, id: \.entry.position) { missingRow($0) }
                    if result != nil { Button { choosingFiles = true } label: { Label("Import Music for Missing Songs…", systemImage: "folder.badge.plus") } }
                } header: { Text(result == nil ? "Not in Your Library" : "Still Missing") } footer: {
                    Text(result != nil ? "Add their music from Files, and they take their place."
                         : m.includesAudio ? "The music of songs marked with a note is in this file." : "This file holds information about these songs, but not their music. They are left out until you add the music.")
                }
            }
            if !plan.matches.isEmpty { songs(plan) }
        }
    }

    @ViewBuilder private func choices(_ plan: ShareImportPlan) -> some View {
        let m = plan.manifest, found = plan.matches.count - plan.missing.count
        Section {
            if !plan.matches.isEmpty {
                Text(plan.matches.count == 1 ? (found == 1 ? "This song is in your library." : "This song is not in your library.")
                     : "\(plan.matches.count) songs · \(found) in your library · \(plan.missing.count) missing").font(.subheadline)
            }
            if m.kind.holdsSongs {
                Text(m.includesAudio ? "This file includes music." : "This file holds information only, no music.").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            if !plan.missingWithAudio.isEmpty {
                Toggle(plan.missingWithAudio.count == 1 ? "Add the missing song from the file" : "Add the \(plan.missingWithAudio.count) missing songs from the file", isOn: $addMusic)
                    .accessibilityIdentifier("import.addIncluded")
            }
            if m.kind.holdsSongs, m.kind != .song {
                Toggle(m.kind == .playlist ? "Create the playlist" : "Save as a playlist", isOn: $makePlaylist).accessibilityIdentifier("import.playlist")
            }
            if m.kind.holdsSongs, found > 0 {
                Toggle("Fill in missing song information", isOn: $fillInformation).accessibilityIdentifier("import.fill")
            }
            if let a = m.artist?.profile, !library.store.isFollowing(a.name) { Toggle("Follow \(a.name)", isOn: $follow).accessibilityIdentifier("import.follow") }
            if working { ProgressView("Importing…") }
        } footer: {
            if m.kind.holdsSongs { Text("Songs are added as new files. Your music, playlists and edited information are never replaced.") }
            else if m.kind == .artist { Text("The artist's information is kept on this iPhone, unless you already have some.") }
            else { Text("You are looking at shared figures. They are not added to your own statistics.") }
        }
    }

    @ViewBuilder private var outcome: some View {
        Section {
            if let r = result {
                if let p = r.playlist { done("“\(p.name)” was added to your playlists.") }
                if r.added > 0 { done(r.added == 1 ? "1 song was added to your library." : "\(r.added) songs were added to your library.") }
                if fillInformation { done(r.completed == 0 ? "Nothing was missing in your songs' information." : "Information was filled in for \(r.completed) song\(r.completed == 1 ? "" : "s").") }
            }
            if let kept = artistKept {
                done(kept ? "The artist's information was saved." : "You already have information about this artist. It was kept.")
                if follow { done("You now follow this artist.") }
            }
        }
    }
    private func done(_ s: String) -> some View { Label(s, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent) }

    private func songs(_ plan: ShareImportPlan) -> some View {
        Section("Songs") {
            ForEach(plan.matches, id: \.entry.position) { m in
                HStack(spacing: 10) {
                    Text("\(plan.manifest.kind == .album ? m.entry.trackNumber ?? m.entry.position : m.entry.position)").font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText).frame(minWidth: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.entry.title).lineLimit(1)
                        Text(m.entry.artist ?? "").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: m.found ? "checkmark.circle.fill" : m.entry.audio != nil ? "music.note" : "questionmark.circle").foregroundStyle(m.found ? Theme.accent : .orange)
                        .accessibilityLabel(m.found ? "In your library" : m.entry.audio != nil ? "Missing, its music is in the file" : "Missing")
                }
            }
        }
    }

    private func missingRow(_ m: SharePackage.Match) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(m.entry.title).lineLimit(1)
                Text([m.entry.artist, m.entry.album].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let u = AppleMusicLinkList.tidy(m.entry.appleMusicURL) {
                Button { AppleMusicLinks.copy(u) } label: { Image(systemName: "link") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy the Apple Music link of \(m.entry.title)")
            }
        }
    }

    // MARK: figures and artists

    @ViewBuilder private func figures(_ f: SharePackage.Figures) -> some View {
        Section("Figures") { ForEach(f.numbers, id: \.label) { LabeledContent($0.label, value: $0.value) } }
        ranked("Top Artists", f.topArtists); ranked("Top Songs", f.topSongs); ranked("Top Albums", f.topAlbums)
        if !f.milestones.isEmpty { Section("Milestones") { ForEach(f.milestones, id: \.label) { LabeledContent($0.label, value: $0.value) } } }
        if !f.records.isEmpty { Section("Records") { ForEach(f.records, id: \.label) { LabeledContent($0.label, value: $0.value) } } }
    }
    @ViewBuilder private func ranked(_ title: String, _ list: [SharePackage.Figures.Ranked]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, r in
                    HStack(spacing: 10) {
                        Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(Theme.accent).frame(minWidth: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).lineLimit(1)
                            if let d = r.detail { Text(d).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                        }
                        Spacer(minLength: 4)
                        Text("\(r.plays) plays").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }

    @ViewBuilder private func artist(_ p: ArtistProfile) -> some View {
        if let s = p.summary?.extract, !s.isEmpty { Section { Text(s).font(.subheadline) } header: { Text("About") } footer: { Text(p.summary?.attribution ?? "") } }
        if !p.genres.isEmpty { Section("Genres") { Text(p.genres.prefix(8).joined(separator: ", ")).font(.subheadline) } }
        if !p.discography.isEmpty {
            Section("Releases") { ForEach(Array(p.discography.prefix(60).enumerated()), id: \.offset) { _, r in LabeledContent(r.title, value: r.year.map(String.init) ?? "") } }
        }
        let links = p.links.filter { AppleMusicLinkList.tidy($0.url) == nil }.compactMap { l in URL(string: l.url).flatMap { $0.scheme == "https" ? (l.kind, $0) : nil } }
        if !links.isEmpty { Section("Links") { ForEach(Array(links.prefix(12).enumerated()), id: \.offset) { _, l in Link(l.0, destination: l.1) } } }
        if let u = AppleMusicLinkList.tidy(p.catalogueURL) { Section { Button { AppleMusicLinks.copy(u) } label: { Label("Copy Apple Music Link", systemImage: "link") } } }
    }

    private func run(_ plan: ShareImportPlan) {
        if let a = plan.manifest.artist?.profile {
            artistKept = library.keepArtist(a)
            if follow { library.setFollowing(a.name, true, catalogueId: a.catalogueId) }
            return
        }
        working = true
        library.importShare(plan, addMusic: addMusic, fillInformation: fillInformation, makePlaylist: makePlaylist) { r in working = false; result = r }
    }
}
