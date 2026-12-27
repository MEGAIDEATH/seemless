import SwiftUI
import Charts
import SeemlessCore

/// The Loops tab: statistics about looping (from recorded listens only) and the saved loops.
struct LoopsTabView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    enum Page: String, CaseIterable { case insights = "Insights", saved = "Saved Loops" }
    @Binding var path: NavigationPath
    @State private var page: Page = .insights

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Picker("Show", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
                switch page {
                case .insights: LoopInsightsView()
                case .saved: SavedLoopsView(embedded: true)
                }
            }
            .pageDestinations()
            .navigationTitle(page == .insights ? "Loops" : "Saved Loops")
            .themedBackground()
        }
    }
}

struct LoopInsightsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    enum Period: String, CaseIterable { case daily = "Days", weekly = "Weeks", monthly = "Months" }
    @State private var stats: LoopStatistics?
    @State private var period: Period = .daily
    @State private var editorTrack: Track?

    var body: some View {
        ScrollView {
            if let s = stats { content(s) } else { ProgressView().padding(40) }
        }
        .task(id: "\(library.historyVersion)-\(library.loops.count)") { await load() }
        .sheet(item: $editorTrack) { LoopEditorView(track: $0, editing: nil) }
    }

    private func load() async {
        let records = library.history.records, loops = library.loops, today = LocalDate.today()
        stats = await Task.detached(priority: .userInitiated) { LoopStatistics.compute(records: records, loops: loops, today: today) }.value
    }

    @ViewBuilder private func content(_ s: LoopStatistics) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if !library.settings.loopFeaturesEnabled {
                Label("Loop features are off (Settings › Smart Loop). Songs play normally; your saved loops and statistics are kept.", systemImage: "pause.circle")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            NavigationLink { LoopAvailabilityView() } label: {
                Label("Loop Availability", systemImage: "list.bullet.rectangle").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("insights.availability")
            if let t = player.current, library.settings.loopFeaturesEnabled {
                Button { editorTrack = t } label: {
                    Label("Open the Loop Editor for “\(t.title)”", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
            if s.repetitions == 0 {
                Text(library.history.records.isEmpty
                     ? "No listening history yet. Statistics appear once you have listened with seamless loops on."
                     : "No loop repetitions in your history yet. Each time a seamless loop starts over, it counts here.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    tile("Repetitions", "\(s.repetitions)")
                    tile("Time in loops", duration(s.loopedMs))
                    tile("Songs looped", "\(s.songsLooped)")
                    tile("Days with loops", "\(s.daysWithLoops)")
                    if let a = s.averageRepetitionMs { tile("Average repetition", duration(a)) }
                    if let a = s.averageRepetitionsPerDay { tile("Repetitions per looping day", String(format: "%.1f", a)) }
                }
                chart(s)
                sourceSection(s)
                songList("Most Looped", s.mostLooped, detail: { "\($0.repetitions)× · \(duration($0.loopedMs))" })
                songList("Recently Looped", s.recentlyLooped, detail: { Date(timeIntervalSince1970: Double($0.lastLoopedAt) / 1000).formatted(date: .abbreviated, time: .shortened) })
            }
            savedSection(s)
            coverage(s)
        }
        .padding(16)
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title2.weight(.bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func chart(_ s: LoopStatistics) -> some View {
        let buckets: [LoopStatistics.Bucket] = period == .daily ? s.daily : period == .weekly ? s.weekly : s.monthly
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Repetitions").font(.headline)
                Spacer()
                Picker("Period", selection: $period) { ForEach(Period.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).frame(maxWidth: 220)
            }
            Chart(buckets) { b in
                BarMark(x: .value("Period", b.label), y: .value("Repetitions", b.repetitions)).foregroundStyle(Theme.accent)
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
            .frame(height: 170)
            .accessibilityLabel("Repetitions per \(period.rawValue.lowercased()); total \(buckets.reduce(0) { $0 + $1.repetitions })")
        }
    }

    private func sourceSection(_ s: LoopStatistics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Manual and Detected Loops").font(.headline)
            row("Loops you set by hand", "\(s.manualRepetitions) repetitions")
            row("Detected loops", "\(s.detectedRepetitions) repetitions")
            if s.unrecordedSourceRepetitions > 0 {
                row("Not recorded", "\(s.unrecordedSourceRepetitions) repetitions")
                Text("Which kind of loop played is recorded from Seemless 1.2.1+ on; earlier repetitions are counted but not split.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func savedSection(_ s: LoopStatistics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved Loops").font(.headline)
            row("Saved", "\(s.savedLoops) (\(s.savedManual) by hand, \(s.savedDetected) detected)")
            if let a = s.averageSavedLoopMs { row("Average length", duration(a)) }
            if let l = s.longestSavedLoopMs { row("Longest", duration(l)) }
        }
    }

    @ViewBuilder private func coverage(_ s: LoopStatistics) -> some View {
        if let start = s.historyStarts {
            Text("Based on listening history since \(start.description). Repetitions and time are what was actually heard; nothing is estimated.\(library.settings.historyEnabled ? "" : " History is turned off, so new listens are not counted.")")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }

    private func songList(_ title: String, _ songs: [LoopStatistics.Song], detail: @escaping (LoopStatistics.Song) -> String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(songs.prefix(5)) { song in
                HStack(spacing: 12) {
                    ArtworkImage(trackId: song.localTrackId.flatMap { library.track($0)?.hasArtwork == true ? $0 : nil }, size: 40, corner: 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).lineLimit(1)
                        Text(song.artist ?? "").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                    Spacer()
                    Text(detail(song)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                }
                .contentShape(Rectangle())
                .onTapGesture { if let id = song.localTrackId, let t = library.track(id) { player.play([t], startAt: 0, shuffle: false) } }
            }
        }
    }

    private func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a); Spacer(); Text(b).foregroundStyle(Theme.secondaryText) }.font(.subheadline)
    }

    private func duration(_ ms: Int64) -> String {
        let s = ms / 1000
        if s >= 3600 { return String(format: "%lldh %02lldm", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%lldm %02llds", s / 60, s % 60) }
        return "\(s) s"
    }
}
