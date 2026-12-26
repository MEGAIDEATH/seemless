import SwiftUI
import SeemlessCore

/// A song's loop status with its explanation (song info, lists).
struct LoopAvailabilityBadge: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let status: LoopAvailability
    var compact = false
    var body: some View {
        if compact {
            Label(status.label, systemImage: status.symbol).font(.caption2).foregroundStyle(color).labelStyle(.titleAndIcon)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label(status.label, systemImage: status.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                Text(status.explanation).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("loopStatus")
        }
    }
    private var color: Color {
        switch status {
        case .savedLoops, .candidates: return Theme.accent
        default: return Theme.secondaryText
        }
    }
}

/// Loop Insights › Loop Availability: every song by loop status, filterable and sortable.
struct LoopAvailabilityView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    enum Sort: String, CaseIterable { case title = "Title", artist = "Artist", status = "Status" }
    @State private var filter: LoopAvailability?
    @State private var sort: Sort = .title
    @State private var info: Track?

    private var rows: [(Track, LoopAvailability)] {
        let all = library.tracks.map { ($0, library.loopAvailability($0)) }
        let f = all.filter { filter == nil || $0.1 == filter }
        switch sort {
        case .title: return f.sorted { $0.0.title.localizedCaseInsensitiveCompare($1.0.title) == .orderedAscending }
        case .artist: return f.sorted { ($0.0.displayArtist, $0.0.title) < ($1.0.displayArtist, $1.0.title) }
        case .status:
            let order = LoopAvailability.allCases
            return f.sorted { (order.firstIndex(of: $0.1)!, $0.0.title) < (order.firstIndex(of: $1.1)!, $1.0.title) }
        }
    }

    var body: some View {
        let counts = Dictionary(grouping: library.tracks.map { library.loopAvailability($0) }, by: { $0 }).mapValues(\.count)
        let list = rows
        ThemedList(grouped: true) {
            Section {
                Picker("Show", selection: $filter) {
                    Text("All Songs (\(library.tracks.count))").tag(LoopAvailability?.none)
                    ForEach(LoopAvailability.allCases, id: \.self) { s in
                        if (counts[s] ?? 0) > 0 || s == filter { Text("\(s.label) (\(counts[s] ?? 0))").tag(LoopAvailability?.some(s)) }
                    }
                }
                Picker("Sort by", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) } }
                if let f = filter { Text(f.explanation).font(.footnote).foregroundStyle(Theme.secondaryText) }
            }
            Section {
                if list.isEmpty { Text("No songs in this group.").foregroundStyle(Theme.secondaryText) }
                ForEach(list, id: \.0.id) { t, s in
                    Button { player.play([t], startAt: 0, shuffle: false) } label: {
                        HStack(spacing: 12) {
                            ArtworkImage(trackId: t.id, size: 40, corner: 5)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).lineLimit(1)
                                Text(t.displayArtist).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                                LoopAvailabilityBadge(status: s, compact: true)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("availability.\(t.title)")
                    .contextMenu {
                        Button { info = t } label: { Label("Song Info", systemImage: "info.circle") }
                        if library.settings.loopFeaturesEnabled {
                            if s == .notAnalyzed || s == .noSuitableLoop { Button { analysis.analyze(t, force: true) } label: { Label("Find Loops Now", systemImage: "wand.and.stars") } }
                            Button { library.setUnloopable(t.id, !t.unloopable); player.applyLoop() } label: {
                                Label(t.unloopable ? "Allow Looping Again" : "Never Loop This Song", systemImage: t.unloopable ? "infinity" : "arrow.right.to.line")
                            }
                        }
                    }
                }
            } header: { Text("\(list.count) song\(list.count == 1 ? "" : "s")") }
        }
        .navigationTitle("Loop Availability")
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }
}
