import SwiftUI
import SeemlessCore

/// A Download button beside a song, a release or an artist. It opens the choices for what it stands on.
struct DownloadButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let what: String
    /// Drawn on artwork.
    var onArtwork = false
    let request: () -> DownloadRequest
    @State private var shown: DownloadRequest?

    var body: some View {
        Button { shown = request() } label: {
            Image(systemName: "arrow.down.circle").font(.title3.weight(.medium)).foregroundStyle(onArtwork ? Color.white : Theme.accent)
                .padding(onArtwork ? 5 : 0)
                .background { if onArtwork { Circle().fill(.black.opacity(0.45)) } }
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Download \(what)")
        .accessibilityIdentifier("download.\(what)")
        .sheet(item: $shown) { DownloadSheet(request: $0) }
    }
}

/// Choosing what to download, seeing what is available, and confirming it.
struct DownloadSheet: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var downloads: DownloadQueueManager
    @Environment(\.dismiss) private var dismiss
    @StateObject private var lookup: DownloadLookup

    init(request: DownloadRequest) { _lookup = StateObject(wrappedValue: DownloadLookup(request)) }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .themedBackground(grouped: true)
                .navigationTitle("Download")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { if canGoBack { Button("Back") { lookup.back() }.accessibilityIdentifier("download.back") } }
                }
        }
        .onAppear { if lookup.request.isSingleChoice, case .choose = lookup.step { lookup.choose(.song, library: library, downloads: downloads) } }
        .onDisappear { lookup.stop() }
        .presentationDetents([.large])
        .tint(Theme.accent)
    }

    private var canGoBack: Bool { if lookup.request.isSingleChoice { return false }; switch lookup.step { case .choose, .added: return false; default: return true } }

    @ViewBuilder private var content: some View {
        switch lookup.step {
        case .choose: DownloadChoices(request: lookup.request, artist: lookup.artistName, included: $lookup.included) { lookup.choose($0, library: library, downloads: downloads) }
        case .working(let text, let done): working(text, done)
        case .releases(let list):
            ReleasePicker(releases: list, isCut: lookup.isCut, included: $lookup.included, picked: $lookup.picked) { lookup.choose($0, library: library, downloads: downloads) }
        case .tracks(let list):
            TrackPicker(songs: list, picked: $lookup.picked) { lookup.choose($0, library: library, downloads: downloads) }
        case .review(let plan): DownloadReview(plan: plan, free: downloads.availableStorage, onlyWhileOpen: downloads.onlyWhileOpen) { lookup.added(downloads.add(plan.available, since: lookup.compared)) }
        case .failed(let text): failed(text)
        case .added(let n): added(n)
        }
    }

    private func working(_ text: String, _ done: Double?) -> some View {
        VStack(spacing: 16) {
            if let done { ProgressView(value: done).frame(maxWidth: 220) } else { ProgressView().controlSize(.large) }
            Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .padding(32)
        .accessibilityElement(children: .combine)
    }

    private func failed(_ text: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.magnifyingglass").font(.system(size: 40)).foregroundStyle(Theme.secondaryText)
            Text(text).multilineTextAlignment(.center)
            if lookup.request.isSingleChoice { Button("Try Again") { lookup.choose(.song, library: library, downloads: downloads) }.buttonStyle(.bordered) }
            else { Button("Back") { lookup.back() }.buttonStyle(.bordered) }
        }
        .padding(32)
        .accessibilityIdentifier("download.failed")
    }

    private func added(_ n: Int) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 60)).foregroundStyle(Theme.accent)
            Text(n == 0 ? "Nothing new to download" : n == 1 ? "1 song is on its way" : "\(n) songs are on their way").font(.title3.weight(.semibold))
            Text("Each song is checked when it arrives and then appears in your library.").font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            NavigationLink { DownloadsView() } label: { Text("Show Downloads").frame(maxWidth: 240) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .accessibilityIdentifier("download.show")
            Button("Done") { dismiss() }.controlSize(.large).accessibilityIdentifier("download.done")
        }
        .padding(32)
    }
}

// MARK: - what to download

private struct DownloadChoices: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let request: DownloadRequest
    let artist: String
    @Binding var included: Set<ReleaseType>
    let choose: (DownloadLookup.Choice) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                switch request.context {
                case .song:
                    group(nil) {
                        card("music.note", "Download Song", request.title, .song)
                        card("square.stack", "Download Entire Album", request.song?.album ?? "The album this song is on", .album)
                        card("checklist", "Choose Tracks", "Pick songs from the album", .chooseTracks)
                    }
                    artistGroup
                case .album:
                    group(nil) {
                        card("square.stack", "Download Entire Album", album, .album)
                        card("checklist", "Choose Tracks", "Pick songs from the album", .chooseTracks)
                    }
                case .artist: artistGroup
                }
                Text("The names are looked up in Apple’s catalogue and, for credits and covers, on MusicBrainz and the Cover Art Archive. Audius and the Internet Archive are asked for the artist’s downloads. Only full songs that the artist or label offers for download are used, so many songs will not be available. Every song is saved as AAC.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 4)
            }
            .padding(16)
        }
    }

    private var album: String {
        [request.album?.name, request.album?.trackCount.map { "\($0) song\($0 == 1 ? "" : "s")" }].compactMap { $0 }.joined(separator: " · ")
    }

    private var artistGroup: some View {
        VStack(spacing: 14) {
            group(request.context == .artist ? nil : "Download Artist") {
                card("music.note.list", "Download All Songs", "\(kinds), each song once", .allSongs)
                card("square.stack.3d.up", "Download All Albums", "Only full albums", .allAlbums)
                card("checklist", "Choose Albums", "Pick from the discography", .chooseAlbums)
            }
            VStack(spacing: 0) {
                ForEach([ReleaseType.single, .ep, .compilation], id: \.self) { t in
                    Toggle("Include \(t.plural)", isOn: Binding(get: { included.contains(t) }, set: { if $0 { included.insert(t) } else { included.remove(t) } }))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .accessibilityIdentifier("download.include.\(t.rawValue)")
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    /// "Albums, EPs and singles", as switched on below the choices.
    private var kinds: String {
        let l = ["Albums"] + [ReleaseType.ep, .single, .compilation].filter(included.contains).map { $0 == .ep ? "EPs" : $0.plural.lowercased() }
        return l.count == 1 ? "Only albums" : l.dropLast().joined(separator: ", ") + " and " + l.last!
    }

    private var header: some View {
        VStack(spacing: 10) {
            Group {
                if let id = request.artworkTrackId { ArtworkImage(trackId: id, size: 150, corner: request.context == .artist ? 75 : 12) }
                else if request.context == .artist {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 96)).foregroundStyle(Theme.secondaryText)
                } else { RemoteArtwork(url: request.artworkURL, size: 150, corner: 12) }
            }
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            Text(request.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            if request.context != .artist { Text(request.artist ?? "").font(.body).foregroundStyle(Theme.secondaryText) }
        }
        .padding(.top, 8)
    }

    private func group<C: View>(_ title: String?, @ViewBuilder _ rows: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 0) { rows() }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func card(_ icon: String, _ title: String, _ text: String, _ c: DownloadLookup.Choice) -> some View {
        Button { choose(c) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                    .frame(width: 38, height: 38).background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    Text(text).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("download.choice.\(title)")
    }
}

/// The artist's discography with check marks, by kind of release.
private struct ReleasePicker: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let releases: [CatalogueItem]
    let isCut: Bool
    @Binding var included: Set<ReleaseType>
    @Binding var picked: Set<String>
    let confirm: ([CatalogueItem]) -> Void

    var body: some View {
        let groups = ArtistDiscography.groups(releases)
        let shown = groups.filter { $0.type == .album || included.contains($0.type) }
        let chosen = shown.flatMap(\.releases).filter { picked.contains($0.id) }
        VStack(spacing: 0) {
            let kinds = groups.map(\.type).filter { $0 != .album }
            if !kinds.isEmpty {
                HStack(spacing: 8) { ForEach(kinds, id: \.self) { chip($0) }; Spacer(minLength: 0) }.padding(.horizontal, 16).padding(.vertical, 8)
            }
            ThemedList(grouped: true) {
                ForEach(shown, id: \.type) { g in
                    Section { ForEach(g.releases) { r in row(r) } } header: { PickerHeader(text: "\(g.type.plural) · \(g.releases.count)", ids: g.releases.map(\.id), picked: $picked) }
                }
                if isCut { Section { Text("Apple’s catalogue lists only part of a discography this long, so older releases may be missing.").font(.footnote).foregroundStyle(Theme.secondaryText) } }
            }
            let songs = chosen.compactMap(\.trackCount).reduce(0, +)
            PickerButton(text: chosen.isEmpty ? "Select Releases" : "Continue with \(chosen.count) Release\(chosen.count == 1 ? "" : "s")",
                         note: songs > 0 ? "\(songs) song\(songs == 1 ? "" : "s") on them. You see what is available before anything starts." : nil, enabled: !chosen.isEmpty) { confirm(chosen) }
                .accessibilityIdentifier("download.releases.continue")
        }
    }

    private func chip(_ t: ReleaseType) -> some View {
        let on = included.contains(t)
        return Button { if on { included.remove(t) } else { included.insert(t) } } label: {
            Label(t.plural, systemImage: on ? "checkmark" : "plus").font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).frame(minHeight: 34)
                .foregroundStyle(on ? Theme.accent : Theme.secondaryText)
                .background(Capsule().fill(on ? Theme.accent.opacity(0.16) : Theme.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Include \(t.plural)").accessibilityAddTraits(on ? .isSelected : [])
    }

    private func row(_ r: CatalogueItem) -> some View {
        PickerRow(id: r.id, picked: $picked) {
            RemoteArtwork(url: r.artwork(pixels: 200), size: 52, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name).lineLimit(2).foregroundStyle(.primary)
                Text([r.released ?? r.year.map(String.init), r.trackCount.map { "\($0) song\($0 == 1 ? "" : "s")" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityIdentifier("download.release.\(r.name)")
    }
}

/// The songs of an album with check marks.
private struct TrackPicker: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let songs: [CatalogueItem]
    @Binding var picked: Set<String>
    let confirm: ([CatalogueItem]) -> Void

    var body: some View {
        let discs = Array(Set(songs.map { $0.discNumber ?? 1 })).sorted(), chosen = songs.filter { picked.contains($0.id) }
        VStack(spacing: 0) {
            ThemedList(grouped: true) {
                ForEach(discs, id: \.self) { d in
                    let l = songs.filter { ($0.discNumber ?? 1) == d }
                    Section { ForEach(l) { s in row(s) } } header: { PickerHeader(text: discs.count > 1 ? "Disc \(d)" : "\(l.count) song\(l.count == 1 ? "" : "s")", ids: l.map(\.id), picked: $picked) }
                }
            }
            PickerButton(text: chosen.isEmpty ? "Select Songs" : "Continue with \(chosen.count) Song\(chosen.count == 1 ? "" : "s")", note: nil, enabled: !chosen.isEmpty) { confirm(chosen) }
                .accessibilityIdentifier("download.tracks.continue")
        }
    }
    private func row(_ s: CatalogueItem) -> some View {
        PickerRow(id: s.id, picked: $picked) {
            Text(s.trackNumber.map(String.init) ?? "–").font(.body.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 26)
            Text(s.name).lineLimit(2).foregroundStyle(.primary)
            Spacer(minLength: 4)
            if let ms = s.durationMs { Text(formatTime(ms)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondaryText) }
        }
        .accessibilityIdentifier("download.track.\(s.name)")
    }
}

private struct PickerRow<Content: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let id: String
    @Binding var picked: Set<String>
    @ViewBuilder let content: Content
    var body: some View {
        let on = picked.contains(id)
        Button { if on { picked.remove(id) } else { picked.insert(id) } } label: {
            HStack(spacing: 12) {
                content
                Spacer(minLength: 4)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.accent : Theme.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct PickerHeader: View {
    let text: String
    let ids: [String]
    @Binding var picked: Set<String>
    var body: some View {
        let all = ids.allSatisfy(picked.contains)
        HStack {
            Text(text)
            Spacer()
            Button(all ? "Select None" : "Select All") { if all { picked.subtract(ids) } else { picked.formUnion(ids) } }
                .font(.footnote).textCase(nil)
        }
    }
}

private struct PickerButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let text: String
    let note: String?
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            if let note { Text(note).font(.caption).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).accessibilityHidden(true) }
            Button(action: action) { Text(text).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!enabled)
        }
        .padding(16)
    }
}

// MARK: - what will happen

private struct DownloadReview: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.openURL) private var openURL
    let plan: DownloadPlan
    let free: Int64
    let onlyWhileOpen: Bool
    let confirm: () -> Void
    @State private var asking = false
    private var continues: String { onlyWhileOpen ? "It needs Seemless to stay open." : "It continues in the background." }

    private var count: Int { plan.available.count }
    private var fits: Bool { max(plan.estimatedBytes, plan.libraryBytes) + DownloadQueueManager.reserve < free }
    private var button: String { "Download \(count) Song\(count == 1 ? "" : "s")" }

    var body: some View {
        if count == 0 && !plan.unavailable.isEmpty { NotOfferedView(plan: plan) } else { review }
    }

    private var review: some View {
        VStack(spacing: 0) {
            ThemedList(grouped: true) {
                Section { summary }
                if !plan.unreachable.isEmpty {
                    Section {
                        Label("\(plan.unreachable.joined(separator: " and ")) could not be reached. More songs may be available later.", systemImage: "wifi.exclamationmark")
                            .font(.subheadline)
                    }
                }
                numbers
                if count > 0 { availableSection }
                if !plan.unavailable.isEmpty { unavailableSection }
                if !plan.unlisted.isEmpty { unlistedSection }
            }
            if count > 0 { footer }
        }
        .confirmationDialog("Download \(count) songs?", isPresented: $asking, titleVisibility: .visible) {
            Button(button) { confirm() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This is a large download (\(size)). \(continues) It can be paused at any time.") }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(plan.title).font(.headline)
            Text(sentence).font(.subheadline).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("download.summary")
        }
        .padding(.vertical, 4)
    }

    private var sentence: String {
        if count > 0 { return count == plan.songCount ? "Every song is available as a full, authorized download." : "\(count) of \(plan.songCount) songs are available as full, authorized downloads." }
        if plan.unavailable.isEmpty { return plan.inQueue > 0 ? "Everything is in your library or being downloaded already." : "Everything is in your library already." }
        return "None of these songs is offered as a download."
    }

    private var numbers: some View {
        Section {
            if plan.scope != .song { LabeledContent("Albums and releases", value: "\(plan.albumCount)") }
            if plan.scope != .song { LabeledContent("Songs", value: "\(plan.songCount)") }
            LabeledContent("Available files", value: "\(count)")
            if plan.inLibrary > 0 { LabeledContent("Already in your library, skipped", value: "\(plan.inLibrary)") }
            if plan.inQueue > 0 { LabeledContent("Being downloaded already", value: "\(plan.inQueue)") }
            if plan.duplicates > 0 { LabeledContent("On several releases, taken once", value: "\(plan.duplicates)") }
            LabeledContent("Not offered", value: "\(plan.unavailable.count)")
            if count > 0 { LabeledContent("Download size", value: size) }
            if count > 0 { LabeledContent("Size in your library, as AAC", value: "about " + Self.bytes(plan.libraryBytes)) }
            LabeledContent("Free storage", value: Self.bytes(free))
        } footer: {
            if count > 0 && !fits { Text("There is not enough free storage for all of it. Songs that no longer fit will be listed as failed.").foregroundStyle(.orange) }
        }
    }

    private var size: String {
        if plan.unknownSizes == 0 { return Self.bytes(plan.knownBytes) }
        return "about " + Self.bytes(plan.estimatedBytes) + " (estimated)"
    }

    private var availableSection: some View {
        Section("Will be downloaded") {
            ForEach(plan.available) { e in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.item.name).lineLimit(1)
                        Text(detail(e)).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    if let ms = e.item.durationMs { Text(formatTime(ms)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func detail(_ e: DownloadPlan.Entry) -> String {
        [plan.scope == .song ? e.item.album : nil, e.candidate?.sourceName, format(e), e.candidate?.fileSize.map(Self.bytes), e.candidate?.license]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// "FLAC to AAC", or just "AAC" when nothing is converted.
    private func format(_ e: DownloadPlan.Entry) -> String? {
        guard let k = e.candidate?.kind else { return nil }
        return k == .aac || k == .m4a ? k.label : k.label + " to AAC"
    }

    private var unavailableSection: some View {
        Section {
            ForEach(plan.unavailable) { e in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.item.name).lineLimit(1)
                        Text(e.item.album ?? "").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let u = (e.item.trackURL ?? e.item.albumURL).flatMap(URL.init(string:)) {
                        Button { openURL(u) } label: { Label("Apple Music", systemImage: "arrow.up.forward.app").font(.footnote) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Open \(e.item.name) in Apple Music")
                    }
                }
            }
        } header: { Text("Not offered as a download") } footer: { Text("You can hear or buy these in Apple Music.") }
    }

    private var unlistedSection: some View {
        Section {
            ForEach(plan.unlisted) { r in Text([r.name, r.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.subheadline) }
        } header: { Text("Releases without a song list") } footer: { Text("Apple’s catalogue does not say which songs are on these, so they are not included.") }
    }

    private var footer: some View {
        Button { if plan.isLarge { asking = true } else { confirm() } } label: { Text(button).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .padding(16)
            .accessibilityIdentifier("download.confirm")
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

/// Nothing of what was asked for is offered as a download: why that is, and what the user can do instead.
private struct NotOfferedView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var access: AppleMusicAccess
    @Environment(\.openURL) private var openURL
    let plan: DownloadPlan
    @State private var importing = false

    var body: some View {
        let first = plan.unavailable[0].item, one = plan.unavailable.count == 1
        ThemedList(grouped: true) {
            Section {
                HStack(spacing: 14) {
                    RemoteArtwork(url: first.artwork(pixels: 400), size: 84, corner: 10)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(one ? first.name : plan.title).font(.headline)
                        Text(one ? first.artist ?? "" : "\(plan.songCount) songs").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(.vertical, 4)
                VStack(alignment: .leading, spacing: 6) {
                    Label(one ? "This song is not offered as a download" : "These songs are not offered as downloads", systemImage: "icloud.slash").font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("download.summary")
                    Text(plan.unreachable.isEmpty
                         ? "Seemless can download what artists put up for download on Audius, and Creative Commons releases at the Internet Archive. \(first.artist ?? "This artist") does not offer \(one ? "it" : "them") there. Most music from the charts is not."
                         : "\(plan.unreachable.joined(separator: " and ")) could not be reached, so more may be there later.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                .padding(.vertical, 4)
            }
            Section("What you can do") {
                if let u = first.appleMusicURL {
                    Button { openURL(one ? u : (first.albumURL.flatMap(URL.init(string:)) ?? u)) } label: { Label("Play in Apple Music", systemImage: "arrow.up.forward.app") }.accessibilityIdentifier("download.appleMusic")
                }
                if access.ready { AddToAppleMusicButton(item: one ? first : first.releaseOfSong ?? first) }
                Button { importing = true } label: { Label("Import a File You Have…", systemImage: "square.and.arrow.down") }.accessibilityIdentifier("download.import")
                NavigationLink { FreeMusicView() } label: { Label("Music That Is Ready to Download", systemImage: "arrow.down.circle") }.accessibilityIdentifier("download.free")
            }
            if plan.inLibrary > 0 || plan.inQueue > 0 {
                Section {
                    if plan.inLibrary > 0 { LabeledContent("Already in your library", value: "\(plan.inLibrary)") }
                    if plan.inQueue > 0 { LabeledContent("Being downloaded already", value: "\(plan.inQueue)") }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
            switch r {
            case .success(let urls): library.importFiles(urls)
            case .failure(let e): library.notice = e.localizedDescription
            }
        }
    }
}
