import SwiftUI
import SeemlessCore

/// Account › Auto Fix Tags: corrects and completes the tags of every song once; songs that were fixed carry a mark.
struct TagFixView: View {
    enum Show: String, CaseIterable, Identifiable { case waiting = "Waiting", fixed = "Fixed", unknown = "Not Found"; var id: Self { self } }
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var fixer: TagFixService
    @State private var show = Show.fixed
    @State private var search: FetchTarget?

    var body: some View {
        let songs = library.tracks.filter { !$0.isPlaceholder && !$0.broken }
        let fixed = songs.filter { $0.tagsFixedAt != nil }, unknown = songs.filter { $0.tagsFixedAt == nil && $0.tagsUnknownAt != nil }
        let waiting = songs.filter { $0.tagsFixedAt == nil && $0.tagsUnknownAt == nil }
        let list = show == .fixed ? fixed.sorted { ($0.tagsFixedAt ?? .distantPast) > ($1.tagsFixedAt ?? .distantPast) } : show == .unknown ? unknown : waiting
        ThemedList(grouped: true) {
            Section {
                VStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(Theme.secondaryText.opacity(0.2), lineWidth: 9)
                        Circle().trim(from: 0, to: songs.isEmpty ? 0 : Double(fixed.count) / Double(songs.count))
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text("\(fixed.count)").font(.title.weight(.bold)).minimumScaleFactor(0.5).lineLimit(1)
                            Text("of \(songs.count) fixed").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        .padding(14)
                    }
                    .frame(width: 128, height: 128)
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(fixed.count) of \(songs.count) songs fixed").accessibilityIdentifier("tagfix.count")
                    Text("Seemless finds each song in Apple’s catalogue, corrects its title, artist and album, and adds the numbers, genre, year and cover that are missing. A fixed song is marked and not looked up again.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                if !library.settings.onlineDiscovery {
                    Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true }.accessibilityIdentifier("tagfix.online")
                } else if let p = fixer.progress {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) { Text("\(p.done) of \(p.total): \(p.fixed) fixed, \(p.unknown) not found").font(.footnote) }
                    Button("Stop") { fixer.stop() }
                } else {
                    if !waiting.isEmpty {
                        Button { fixer.fixAll() } label: { Label("Fix \(waiting.count) Song\(waiting.count == 1 ? "" : "s")", systemImage: "wand.and.stars") }.accessibilityIdentifier("tagfix.start")
                    }
                    if !unknown.isEmpty {
                        Button { fixer.fixAll(again: true) } label: { Label("Look Again for \(unknown.count) Not Found", systemImage: "arrow.clockwise") }
                    }
                    if waiting.isEmpty, unknown.isEmpty { Label("Every song is fixed.", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.accent) }
                    if let r = fixer.result { Text(r).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("tagfix.result") }
                }
                Toggle("Fix New Songs by Itself", isOn: $fixer.byItself)
            } footer: {
                Text("Only song, artist and album names are sent. What you typed yourself is never changed, and a song is only fixed when title, artist and length clearly match. The catalogue answers about 20 questions a minute, so a large library takes a while; it goes on where it stopped whenever Seemless is open.")
            }
            Section {
                Picker("Songs", selection: $show) { ForEach(Show.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                if list.isEmpty { Text("No songs here.").foregroundStyle(Theme.secondaryText) }
                ForEach(list.prefix(300)) { t in row(t) }
                if list.count > 300 { Text("and \(list.count - 300) more").font(.footnote).foregroundStyle(Theme.secondaryText) }
            } footer: { if show == .unknown { Text("Tap a song to search for it yourself.") } }
        }
        .sectionMove(show)
        .navigationTitle("Auto Fix Tags").navigationBarTitleDisplayMode(.inline)
        .onAppear { if fixed.isEmpty { show = .waiting } }
        .sheet(item: $search) { MetadataFetcherSheet(target: $0) }
    }

    private func row(_ t: Track) -> some View {
        Button { if t.tagsFixedAt == nil { search = .track(t.id) } } label: {
            HStack(spacing: 12) {
                ArtworkImage(trackId: t.id, size: 46, corner: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).lineLimit(1)
                    Text([t.artist, t.album].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    if t.tagsFixedAt != nil, let o = t.originalTags, o.title != t.title { Text("was “\(o.title)”").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                }
                Spacer(minLength: 4)
                if t.tagsFixedAt != nil { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent).accessibilityLabel("Fixed") }
            }
            .contentShape(Rectangle()).accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if t.tagsFixedAt != nil, t.originalTags != nil { Button { fixer.putBack(t.id) } label: { Label("Put Back the Old Tags", systemImage: "arrow.uturn.backward") } }
            if t.tagsFixedAt == nil { Button { fixer.fix(t.id) } label: { Label("Fix This Song", systemImage: "wand.and.stars") } }
            Button { search = .track(t.id) } label: { Label("Fetch Metadata…", systemImage: "text.magnifyingglass") }
        }
    }
}
