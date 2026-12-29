import SwiftUI
import SeemlessCore

/// Account › Broken Songs: the songs the user marked as broken, to get them again from a table of Apple Music links,
/// or to delete them.
struct BrokenSongsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var links: [UUID: CatalogueItem] = [:]
    @State private var asked = Set<UUID>()
    @State private var looking: (done: Int, total: Int)?
    @State private var work: Task<Void, Never>?
    @State private var problem: String?
    @State private var table: ShareItem?
    @State private var deleting: [UUID]?

    var body: some View {
        let songs = library.tracks.filter(\.broken).sorted { ($0.brokenAt ?? .distantPast) > ($1.brokenAt ?? .distantPast) }
        ThemedList(grouped: true) {
            if songs.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "waveform.badge.exclamationmark").font(.system(size: 44)).foregroundStyle(Theme.accent).accessibilityHidden(true)
                        Text("No Broken Songs").font(.title3.weight(.bold))
                        Text("When a song crackles, stops early or is the wrong one, open its menu and choose Mark as Broken. It is then listed here and left out of mixes.")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                }
            } else {
                Section {
                    if let l = looking {
                        ProgressView(value: Double(l.done), total: Double(max(l.total, 1))) { Text("Looking up link \(min(l.done + 1, l.total)) of \(l.total)…").font(.footnote) }
                        Button("Stop") { work?.cancel(); looking = nil }
                    } else {
                        Button { find(songs) { export(songs) } } label: { Label("Export CSV of Apple Music Links", systemImage: "tablecells") }.accessibilityIdentifier("broken.export")
                        Button { find(songs) { AppleMusicLinks.copy(AppleMusicLinkList.text(items(songs))) } } label: { Label("Copy Apple Music Links", systemImage: "link") }
                    }
                    Button(role: .destructive) { deleting = songs.map(\.id) } label: { Label("Delete All \(songs.count)", systemImage: "trash") }.accessibilityIdentifier("broken.deleteAll")
                } footer: { Text(problem ?? "Links that are not known yet are looked up in Apple’s catalogue. Only artist and song names are sent.") }
                Section("\(songs.count) Song\(songs.count == 1 ? "" : "s")") {
                    ForEach(songs) { t in
                        Button { player.play(songs, startAt: songs.firstIndex { $0.id == t.id } ?? 0) } label: { row(t) }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button(role: .destructive) { deleting = [t.id] } label: { Label("Delete", systemImage: "trash") } }
                            .swipeActions(edge: .leading) { Button { library.setBroken(t.id, false) } label: { Label("Not Broken", systemImage: "checkmark") }.tint(.green) }
                            .contextMenu {
                                Button { library.setBroken(t.id, false) } label: { Label("Not Broken", systemImage: "checkmark") }
                                Button { AppleMusicLinks.copy(t, library: library) } label: { Label("Copy Apple Music Link", systemImage: "link") }
                                Button(role: .destructive) { deleting = [t.id] } label: { Label("Delete", systemImage: "trash") }
                            }
                    }
                }
            }
        }
        .navigationTitle("Broken Songs").navigationBarTitleDisplayMode(.inline)
        .onDisappear { work?.cancel(); looking = nil }
        .sheet(item: $table) { ShareSheet(items: [$0.url]) }
        .confirmationDialog(question, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deleting { library.remove(d) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("The files are deleted from this iPhone, and the songs leave your playlists. Export the links first if you want to get them again.") }
    }

    private var question: String {
        if deleting?.count == 1, let id = deleting?.first, let t = library.track(id) { return "Delete “\(t.title)”?" }
        return "Delete \(deleting?.count ?? 0) broken songs?"
    }

    private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: t.id, size: 46, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).lineLimit(1)
                Text([t.artist, t.album].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1)
                if asked.contains(t.id), links[t.id] == nil { Text("Not found in Apple’s catalogue").font(.caption).foregroundStyle(.orange) }
            }
            Spacer(minLength: 4)
            if let d = t.brokenAt { Text(d.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func items(_ songs: [Track]) -> [CatalogueItem] { songs.compactMap { links[$0.id] } }

    /// Finds the links that are missing, then goes on. What was found stays when it is stopped.
    private func find(_ songs: [Track], then: @escaping () -> Void) {
        for t in songs where links[t.id] == nil { let i = AppleMusicLinks.item(t); if i.appleMusicLink != nil { links[t.id] = i } }
        let open = songs.filter { links[$0.id] == nil && !asked.contains($0.id) }
        problem = nil
        guard !open.isEmpty else { finish(songs, then); return }
        guard library.settings.onlineDiscovery else {
            problem = "Turn on Online Discovery in New, so that Seemless can look up \(open.count) missing link\(open.count == 1 ? "" : "s")."
            if !items(songs).isEmpty { then() }
            return
        }
        looking = (0, open.count)
        work = Task { @MainActor in
            for (n, t) in open.enumerated() {
                do {
                    let i = try await Catalogue.shared.tracks.complete(AppleMusicLinks.item(t))
                    if Task.isCancelled { return }
                    asked.insert(t.id)
                    if let i, i.appleMusicLink != nil { links[t.id] = i }
                } catch {
                    if Task.isCancelled { return }
                    problem = "Some links could not be looked up. \(error.localizedDescription)"
                    break
                }
                looking = (n + 1, open.count)
            }
            looking = nil
            finish(songs, then)
        }
    }

    private func finish(_ songs: [Track], _ then: () -> Void) {
        if items(songs).isEmpty { if problem == nil { problem = "Apple’s catalogue does not know these songs." } } else { then() }
    }

    private func export(_ songs: [Track]) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Broken songs.csv")
        do { try AppleMusicLinkList.csv(items(songs)) { _ in .whole }.write(to: u, options: .atomic); table = ShareItem(url: u) }
        catch { library.notice = "The table could not be written. \(error.localizedDescription)" }
    }
}
