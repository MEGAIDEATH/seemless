import SwiftUI
import SeemlessCore

/// Everything that was downloaded, day by day. A song that has left the library can be fetched again from here.
struct DownloadHistoryView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var downloads: DownloadQueueManager
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var clearing = false

    private var days: [(day: Date, entries: [DownloadHistory.Entry])] {
        let by = Dictionary(grouping: downloads.history.entries) { Calendar.current.startOfDay(for: $0.date) }
        return by.keys.sorted(by: >).map { ($0, by[$0] ?? []) }
    }

    var body: some View {
        ThemedList(grouped: true) {
            ForEach(days, id: \.day) { d in
                Section(d.day.formatted(date: .long, time: .omitted)) { ForEach(d.entries) { row($0) } }
            }
        }
        .overlay { if downloads.history.entries.isEmpty { Text("Songs you download are listed here.").foregroundStyle(Theme.secondaryText) } }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Clear") { clearing = true }.disabled(downloads.history.entries.isEmpty).accessibilityIdentifier("downloads.history.clear")
            }
        }
        .confirmationDialog("Clear the download history?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { downloads.clearHistory() }
        } message: { Text("The songs stay in your library.") }
    }

    private func row(_ e: DownloadHistory.Entry) -> some View {
        let track = library.track(e.id)
        return HStack(spacing: 12) {
            if track != nil { ArtworkImage(trackId: e.id, size: 48, corner: 6) } else { RemoteArtwork(url: e.item.artwork(pixels: 200), size: 48, corner: 6) }
            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? e.item.name).lineLimit(1)
                Text([track?.artist ?? e.item.artist, track?.album ?? e.item.album].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                Text("from \(e.candidate.sourceName)" + (track == nil ? " · removed from your library" : "")).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 4)
            if let track {
                Button { player.play([track], startAt: 0, shuffle: false) } label: { Image(systemName: "play.circle.fill").font(.title2).frame(width: 44, height: 44) }
                    .buttonStyle(.borderless).accessibilityLabel("Play \(track.title)")
            } else if downloads.queue.items.contains(where: { $0.item.id == e.item.id && $0.isPending }) {
                ProgressView().frame(width: 44, height: 44).accessibilityLabel("On its way")
            } else {
                Button { downloads.add([.init(item: e.item, status: .available(e.candidate))]) } label: { Image(systemName: "arrow.down.circle").font(.title2).frame(width: 44, height: 44) }
                    .buttonStyle(.borderless).accessibilityLabel("Download \(e.item.name) again")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.history.\(e.item.name)")
    }
}
