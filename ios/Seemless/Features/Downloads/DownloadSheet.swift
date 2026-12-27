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
    @EnvironmentObject var downloads: DownloadManager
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
        .onDisappear { lookup.stop() }
        .presentationDetents([.large])
        .tint(Theme.accent)
    }

    private var canGoBack: Bool { switch lookup.step { case .choose, .added: return false; default: return true } }

    @ViewBuilder private var content: some View {
        switch lookup.step {
        case .choose: DownloadChoices(request: lookup.request, artist: lookup.artistName) { lookup.choose($0, library: library, downloads: downloads) }
        case .working(let text, let done): working(text, done)
        case .releases(let list, let albumsOnly):
            ReleasePicker(releases: list, albumsOnly: albumsOnly, picked: $lookup.picked) { lookup.choose($0, library: library, downloads: downloads) }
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
            Button("Back") { lookup.back() }.buttonStyle(.bordered)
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
    let choose: (DownloadLookup.Choice) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                switch request.context {
                case .song:
                    group(nil) {
                        card("music.note", "Download Song", request.title, .song)
                        card("square.stack", "Download Album", request.song?.album ?? "The album this song is on", .album)
                    }
                    artistGroup
                case .album:
                    group(nil) {
                        card("square.stack", "Download This Album", album, .album)
                        card("person.crop.square", "Download Artist’s Discography", "Everything by \(artist), each song once", .allSongs)
                    }
                case .artist: artistGroup
                }
                Text("The names are looked up in Apple’s catalogue. Audius and the Internet Archive are then asked for the artist’s downloads. Only full songs that the artist or label offers for download are used, so many songs will not be available.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 4)
            }
            .padding(16)
        }
    }

    private var album: String {
        [request.album?.name, request.album?.trackCount.map { "\($0) song\($0 == 1 ? "" : "s")" }].compactMap { $0 }.joined(separator: " · ")
    }

    private var artistGroup: some View {
        group(request.context == .artist ? nil : "Download Artist") {
            card("music.note.list", "Download All Songs", "Albums, EPs and singles, each song once", .allSongs)
            card("square.stack.3d.up", "Download All Albums", "Without EPs and singles", .allAlbums)
            card("checklist", "Choose Albums to Download", "Pick from the artist’s albums", .chooseAlbums)
            card("checkmark.circle", "Download Selected Releases", "Pick albums, EPs and singles", .chooseReleases)
        }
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

/// The artist's releases with check marks.
private struct ReleasePicker: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let releases: [CatalogueItem]
    let albumsOnly: Bool
    @Binding var picked: Set<String>
    let confirm: ([CatalogueItem]) -> Void
    @State private var format = "All"

    private var shown: [CatalogueItem] { format == "All" ? releases : releases.filter { $0.releaseFormat == format } }

    var body: some View {
        let list = shown
        VStack(spacing: 0) {
            if !albumsOnly {
                Picker("Show", selection: $format) {
                    Text("All").tag("All"); Text("Albums").tag("Album"); Text("EPs").tag("EP"); Text("Singles").tag("Single")
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
            }
            ThemedList(grouped: true) {
                Section {
                    ForEach(list) { r in row(r) }
                } header: {
                    HStack {
                        Text(albumsOnly ? "\(list.count) albums" : "\(list.count) releases")
                        Spacer()
                        let all = list.allSatisfy { picked.contains($0.id) }
                        Button(all ? "Select None" : "Select All") { if all { picked.subtract(list.map(\.id)) } else { picked.formUnion(list.map(\.id)) } }
                            .font(.footnote).textCase(nil).disabled(list.isEmpty)
                    }
                }
            }
            Button { confirm(releases.filter { picked.contains($0.id) }) } label: {
                Text(picked.isEmpty ? "Select Releases" : "Continue with \(picked.count) Release\(picked.count == 1 ? "" : "s")").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(picked.isEmpty)
            .padding(16)
            .accessibilityIdentifier("download.releases.continue")
        }
    }

    private func row(_ r: CatalogueItem) -> some View {
        let on = picked.contains(r.id)
        return Button { if on { picked.remove(r.id) } else { picked.insert(r.id) } } label: {
            HStack(spacing: 12) {
                RemoteArtwork(url: r.artwork(pixels: 200), size: 52, corner: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name).lineLimit(2).foregroundStyle(.primary)
                    Text([r.releaseFormat, r.year.map(String.init), r.trackCount.map { "\($0) song\($0 == 1 ? "" : "s")" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 4)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.accent : Theme.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("download.release.\(r.name)")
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
    private var fits: Bool { plan.estimatedBytes + DownloadManager.reserve < free }
    private var button: String { "Download \(count) Song\(count == 1 ? "" : "s")" }

    var body: some View {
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
        if plan.songCount == 1 { return "This song is unavailable for download. No source Seemless may use offers it as a full song." }
        return "None of these songs is available for download. No source Seemless may use offers them as full songs."
    }

    private var numbers: some View {
        Section {
            if plan.scope != .song { LabeledContent("Albums and releases", value: "\(plan.albumCount)") }
            if plan.scope != .song { LabeledContent("Songs", value: "\(plan.songCount)") }
            LabeledContent("Available files", value: "\(count)")
            if plan.inLibrary > 0 { LabeledContent("Already in your library, skipped", value: "\(plan.inLibrary)") }
            if plan.inQueue > 0 { LabeledContent("Being downloaded already", value: "\(plan.inQueue)") }
            if plan.duplicates > 0 { LabeledContent("On several releases, taken once", value: "\(plan.duplicates)") }
            LabeledContent("Unavailable", value: "\(plan.unavailable.count)")
            if count > 0 { LabeledContent("Download size", value: size) }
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
        [plan.scope == .song ? e.item.album : nil, e.candidate?.kind?.label, e.candidate?.fileSize.map(Self.bytes), e.candidate?.sourceName, e.candidate?.license]
            .compactMap { $0 }.joined(separator: " · ")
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
        } header: { Text("Unavailable for download") } footer: { Text("You can hear or buy these in Apple Music.") }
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
