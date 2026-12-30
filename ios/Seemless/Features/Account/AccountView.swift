import SwiftUI
import SeemlessCore

/// Account: the user's musical identity. Picture and name, followed artists, Replays, milestones and listening
/// statistics, then Battery Saver, Loops, Sync, the profile export, Settings and Diagnostics. There is no online account.
struct AccountView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var sync: SyncService
    @EnvironmentObject var motion: MotionArtworkService
    @State private var editing = false
    @StateObject private var stats = AccountStatsModel()

    var body: some View {
        let s = stats.stats ?? .init()
        ScrollView {
            VStack(spacing: 0) {
                header(s)
                following
                HomeSectionTitle(title: "Replay", subtitle: "Your months and years in music") { ReplaysView() }
                ReplayShelf()
                HomeSectionTitle(title: "Your Milestones") { MilestonesView() }
                MilestoneShelf()
                listening(s)
                HomeSectionTitle(title: "Seemless")
                BatterySaverCard()
                RowGroup {
                    NavigationLink(value: HomeRoute.loops) { AccountRow(icon: "infinity", title: "Loops", value: library.loops.isEmpty ? nil : "\(library.loops.count)") }
                        .accessibilityIdentifier("account.loops")
                    RowDivider()
                    NavigationLink { SyncView() } label: { AccountRow(icon: "arrow.triangle.2.circlepath.icloud", title: "Sync", value: syncText) }
                        .accessibilityIdentifier("account.sync")
                    RowDivider()
                    NavigationLink { ProfileExportView(service: library.backup) } label: { AccountRow(icon: "square.and.arrow.up.on.square", title: "Export My Seemless Profile") }
                        .accessibilityIdentifier("account.export")
                    RowDivider()
                    NavigationLink(value: HomeRoute.settings) { AccountRow(icon: "gearshape", title: "Settings") }
                        .accessibilityIdentifier("account.settings")
                    RowDivider()
                    NavigationLink { TagFixView() } label: { AccountRow(icon: "wand.and.stars", title: "Auto Fix Tags", value: fixText) }
                        .accessibilityIdentifier("account.tagfix")
                    RowDivider()
                    NavigationLink { MotionArtworkView() } label: { AccountRow(icon: "sparkles.tv", title: "Animated Artwork", value: motion.index.clips == 0 ? nil : "\(motion.index.clips) saved") }
                        .accessibilityIdentifier("account.motion")
                    RowDivider()
                    NavigationLink { BrokenSongsView() } label: { AccountRow(icon: "waveform.badge.exclamationmark", title: "Broken Songs", value: brokenText) }
                        .accessibilityIdentifier("account.broken")
                    RowDivider()
                    NavigationLink { DiagnosticsView() } label: { AccountRow(icon: "stethoscope", title: "Diagnostics") }
                        .accessibilityIdentifier("account.diagnostics")
                }
            }
            .buttonStyle(.plain)
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editing) { ProfileEditor() }
        .onAppear { stats.refresh(library) }
        .onChange(of: library.historyVersion) { _ in stats.refresh(library) }
    }

    private var brokenText: String? { let n = library.tracks.lazy.filter(\.broken).count; return n == 0 ? nil : "\(n)" }

    private var fixText: String? { let n = library.tracks.lazy.filter { $0.tagsFixedAt != nil }.count; return n == 0 ? nil : "\(n) fixed" }

    private var syncText: String {
        if sync.isOn, library.settings.batterySaver { return "Paused" }
        switch sync.status {
        case .off: return "Off"
        case .idle: return "On"
        case .working: return "Syncing…"
        case .failed: return "Failed"
        case .question: return "Needs an answer"
        }
    }

    private func header(_ s: AccountStatsModel.Stats) -> some View {
        VStack(spacing: 10) {
            ProfileAvatar(size: 150).shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            Text(library.settings.profileName?.isEmpty == false ? library.settings.profileName! : "Your Profile")
                .font(.title.weight(.bold)).multilineTextAlignment(.center)
            if s.allMinutes >= 60 {
                Text("\(Milestones.format(Int(s.allMinutes / 60))) hours of music").font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            Button("Edit") { editing = true }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 22).padding(.vertical, 8)
                .foregroundStyle(themeObserver.palette.onAccent)
                .background(Theme.accent, in: Capsule())
                .accessibilityLabel("Edit Profile")
                .accessibilityIdentifier("account.edit")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20).padding(.horizontal, 16)
        .background(alignment: .top) { backdrop }
    }

    /// The artwork heard most this month, as a soft light behind the picture.
    @ViewBuilder private var backdrop: some View {
        if let id = topArtists.first?.artworkTrackId {
            ArtworkImage(trackId: id, size: 420, corner: 0).blur(radius: 60).opacity(themeObserver.palette.dark ? 0.45 : 0.3)
                .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                .frame(height: 300).offset(y: -80).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var following: some View {
        let list = library.store.followedArtists
        return NavigationLink { FollowedArtistsView() } label: {
            HStack(spacing: 12) {
                HStack(spacing: -10) {
                    ForEach(list.suffix(3).reversed(), id: \.key) { a in
                        ArtistAvatar(name: a.name, catalogueId: a.catalogueId, size: 34).overlay(Circle().strokeBorder(themeObserver.palette.tile, lineWidth: 2))
                    }
                    if list.isEmpty { Image(systemName: "person.2").foregroundStyle(Theme.accent).frame(minWidth: 34, minHeight: 34).fixedSize() }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Following").font(.headline)
                    Text(list.isEmpty ? "Follow artists to see their new music" : "\(list.count) artist\(list.count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 14).frame(minHeight: 60)
            .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 22)
        .accessibilityElement(children: .combine).accessibilityIdentifier("account.following")
    }

    @ViewBuilder private func listening(_ s: AccountStatsModel.Stats) -> some View {
        HomeSectionTitle(title: "Listening Statistics")
        HStack(spacing: 12) {
            StatTile(title: "This Week", value: "\(s.weekMinutes)", unit: s.weekMinutes == 1 ? "minute" : "minutes", detail: "\(s.weekPlays) plays")
            StatTile(title: "All Time", value: "\(s.allMinutes / 60)", unit: s.allMinutes / 60 == 1 ? "hour" : "hours", detail: "\(s.allSongs) songs · \(s.allArtists) artists")
        }
        .redacted(reason: stats.stats == nil ? .placeholder : [])
        .padding(.horizontal, 16)
        let top = topArtists
        if !top.isEmpty {
            Text("Most Played This Month").font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(top) { a in
                        NavigationLink { ArtistPage(artistId: a.id) } label: {
                            VStack(spacing: 6) {
                                ArtworkImage(trackId: a.artworkTrackId, size: 110, corner: 55)
                                Text(a.name).font(.subheadline).lineLimit(1).frame(width: 110)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        RowGroup {
            NavigationLink(value: HomeRoute.recap) { AccountRow(icon: "chart.bar", title: "Listening Recap") }
                .accessibilityIdentifier("account.recap")
            RowDivider()
            NavigationLink { StatisticsView() } label: { AccountRow(icon: "chart.xyaxis.line", title: "All-time Statistics") }
                .accessibilityIdentifier("account.statistics")
        }
        .padding(.top, 16)
    }

    /// The artists heard most in the last 30 days, as library artists (with their artwork).
    private var topArtists: [ArtistSummary] {
        let labels = stats.stats?.topArtistLabels ?? []
        guard !labels.isEmpty else { return [] }
        let byName = Dictionary(library.index.artists.values.map { (TextKey.fold($0.name), $0) }, uniquingKeysWith: { a, _ in a })
        return Array(labels.compactMap { byName[TextKey.fold($0)] }.prefix(8))
    }
}

/// Account's listening figures, worked out on a background queue from one pass over the history, again
/// only when the history changes (the page used to rebuild every day's summary three times per redraw).
final class AccountStatsModel: ObservableObject {
    struct Stats: Equatable {
        var weekMinutes: Int64 = 0, weekPlays = 0, allMinutes: Int64 = 0, allSongs = 0, allArtists = 0
        var topArtistLabels: [String] = []
    }
    @Published private(set) var stats: Stats?
    private var key = "", generation = 0

    func refresh(_ library: LibraryModel) {
        let today = LocalDate.today()
        let records = library.history.records
        let k = "\(today.epochDay)|\(library.historyVersion)|\(records.count)"
        guard k != key else { return }
        key = k
        generation += 1
        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let days = HistoryStore.daySummaries(records)
            let week = HistoryStore.recap(.week, anyDay: today, today: today, days: days)
            let month = HistoryStore.recap(.month, anyDay: today, today: today, days: days)
            let all = HistoryStore.range(from: nil, to: today, today: today, days: days)
            let s = Stats(weekMinutes: week.minutes, weekPlays: week.plays, allMinutes: all.minutes, allSongs: all.uniqueTracks,
                          allArtists: all.uniqueArtists, topArtistLabels: month.topArtists.map(\.label))
            DispatchQueue.main.async { if let self, self.generation == gen { self.stats = s } }
        }
    }
}

private struct StatTile: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let title: String, value: String, unit: String, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.title.weight(.bold)).monospacedDigit()
                Text(unit).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            Text(detail).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// One switch for everything that costs battery beyond playing music.
struct BatterySaverCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    var body: some View {
        let on = library.settings.batterySaver
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { on }, set: { v in withAnimation { library.settings.batterySaver = v }; player.applySoundSettings() })) {
                HStack(spacing: 14) {
                    Image(systemName: on ? "leaf.fill" : "leaf").font(.body).foregroundStyle(on ? Color.green : Theme.accent).frame(width: 24)
                    Text("Battery Saver")
                }
            }
            .tint(.green).frame(minHeight: 34)
            .accessibilityIdentifier("account.batterySaver")
            Text(on ? "Paused: AutoMix, song analysis, moving visuals, everything online, sync and the Live Activity. Your music, playlists and saved loops play as always."
                    : "For a long day away from a charger: only your music keeps running.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 12)
    }
}

/// Rows on one card (put `RowDivider()` between them).
struct RowGroup<Content: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 0) { content }
            .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
    }
}

struct RowDivider: View { var body: some View { Divider().padding(.leading, 52) } }

struct AccountRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let icon: String, title: String
    var value: String? = nil
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.body).foregroundStyle(Theme.accent).frame(width: 24)
            Text(title).foregroundStyle(.primary)
            Spacer()
            if let value { Text(value).foregroundStyle(Theme.secondaryText) }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 14).frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}
