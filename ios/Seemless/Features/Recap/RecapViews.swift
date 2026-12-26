import SwiftUI
import SeemlessCore

/// Listening Recap: day, week, month and year, from the listening history on this iPhone, with a
/// comparison to the previous period, top songs, artists, albums and genres, hours, calendar and
/// statistics for any range — the Android Recap and statistics dashboard.
struct RecapView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var embedded = false
    @State private var period: RecapPeriod = .week
    @State private var anchor = LocalDate.today()

    var body: some View {
        if embedded { content } else { NavigationStack { content } }
    }

    private var content: some View {
        let today = LocalDate.today()
        let unlocked = library.store.achievements.compactMap { id, d in Achievements.all.first { $0.id == id }.map { ($0.title, d) } }
        let r = library.history.recap(period, anyDay: anchor, today: today, unlocked: unlocked)
        let _ = library.historyVersion
        return ThemedList(grouped: true) {
            Section {
                Picker("Period", selection: $period) {
                    Text("Day").tag(RecapPeriod.day); Text("Week").tag(RecapPeriod.week); Text("Month").tag(RecapPeriod.month); Text("Year").tag(RecapPeriod.year)
                }
                .pickerStyle(.segmented)
                HStack {
                    Button { anchor = PeriodRecaps.previous(period, r.start) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous \(period.rawValue)")
                    Spacer()
                    Text(title(r)).font(.headline)
                    Spacer()
                    Button { anchor = r.end.plusDays(1) } label: { Image(systemName: "chevron.right") }.disabled(r.end >= today).accessibilityLabel("Next \(period.rawValue)")
                }
                .buttonStyle(.borderless)
            }
            if !r.hasListening {
                Text("No listening in this \(period.rawValue).").foregroundStyle(Theme.secondaryText)
            } else {
                Section {
                    HStack(spacing: 16) {
                        stat("\(r.minutes)", "minutes"); stat("\(r.plays)", "plays"); stat("\(r.uniqueArtists)", "artists"); stat("\(r.activeDays)", "days")
                    }
                    if let c = r.change, let pct = c.minutesPercent {
                        Text(pct >= 0 ? "\(pct) % more than the previous \(period.rawValue)" : "\(-pct) % less than the previous \(period.rawValue)")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    ForEach(r.milestones, id: \.self) { Label($0, systemImage: "sparkles").font(.footnote) }
                }
                tops("Top Songs", r.topTracks, plays: true)
                tops("Top Artists", r.topArtists, plays: false)
                tops("Top Albums", r.topAlbums, plays: false)
                tops("Top Genres", r.topGenres, plays: false)
                Section("When you listened") { HourChart(hours: r.hourlyMs).frame(height: 90) }
                if period == .year { Section("Months") { BarRow(values: r.monthlyMs, labels: ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]).frame(height: 90) } }
                if period == .month { Section("Calendar") { CalendarGrid(month: library.history.calendar(year: r.start.year, month: r.start.month)) } }
                if !r.newArtists.isEmpty { Section("Discovered") { Text(r.newArtists.prefix(12).joined(separator: ", ")).font(.footnote) } }
            }
            Section {
                NavigationLink { StatisticsView() } label: { Label("All-time Statistics", systemImage: "chart.xyaxis.line") }
                    .accessibilityIdentifier("recap.statistics")
                NavigationLink { AchievementsView() } label: { Label("Achievements", systemImage: "rosette") }
                    .accessibilityIdentifier("recap.achievements")
                if library.history.years.count >= 2 { NavigationLink { YearCompareView() } label: { Label("Compare Years", systemImage: "arrow.left.arrow.right") } }
            }
        }
        .navigationTitle("Recap")
    }

    private func title(_ r: PeriodRecap) -> String {
        let months = DateFormatter().monthSymbols ?? []
        switch period {
        case .day: return "\(r.start.day) \(months[r.start.month - 1]) \(r.start.year)"
        case .week: return "\(r.start.day) \(months[r.start.month - 1].prefix(3)) – \(r.end.day) \(months[r.end.month - 1].prefix(3))"
        case .month: return "\(months[r.start.month - 1]) \(r.start.year)"
        case .year: return "\(r.start.year)"
        }
    }

    private func stat(_ v: String, _ k: String) -> some View {
        VStack { Text(v).font(.title2.weight(.bold).monospacedDigit()); Text(k).font(.caption).foregroundStyle(Theme.secondaryText) }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private func tops(_ title: String, _ list: [Tally], plays: Bool) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(Array(list.prefix(5).enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 10) {
                        Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(Theme.accent).frame(width: 22)
                        if let id = t.artTrackId { ArtworkImage(trackId: id, size: 36) }
                        VStack(alignment: .leading) {
                            Text(t.label).lineLimit(1)
                            if let s = t.sub { Text(s).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                        }
                        Spacer()
                        Text(plays ? "\(t.plays) plays" : "\(t.ms / 60_000) min").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }
}

struct HourChart: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let hours: [Int64]
    var body: some View { BarRow(values: hours, labels: (0..<24).map { $0 % 6 == 0 ? "\($0)" : "" }) }
}

struct BarRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let values: [Int64]
    let labels: [String]
    var body: some View {
        let mx = max(values.max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(values.indices, id: \.self) { i in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.accent.opacity(values[i] > 0 ? 1 : 0.15))
                        .frame(height: max(2, CGFloat(values[i]) / CGFloat(mx) * 70))
                    Text(i < labels.count ? labels[i] : "").font(.system(size: 8)).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Chart")
    }
}

struct CalendarGrid: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let month: CalendarMonth
    var body: some View {
        VStack(spacing: 4) {
            HStack { ForEach(["M", "T", "W", "T", "F", "S", "S"].indices, id: \.self) { i in Text(["M", "T", "W", "T", "F", "S", "S"][i]).font(.caption2).frame(maxWidth: .infinity) } }
            ForEach(month.weeks.indices, id: \.self) { w in
                HStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { d in
                        if let c = month.weeks[w][d] {
                            RoundedRectangle(cornerRadius: 4).fill(c.level == 0 ? Theme.surface : Theme.accent.opacity(0.25 + 0.75 * Double(c.level) / 4))
                                .overlay(Text("\(c.date.day)").font(.system(size: 9)))
                                .frame(height: 26)
                                .accessibilityLabel("\(c.date.day): \(c.listenedMs / 60_000) minutes")
                        } else { Color.clear.frame(height: 26) }
                    }
                }
            }
            Text("\(month.activeDays) days with music · \(month.totalMs / 60_000) minutes").font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }
}

/// Statistics for all time or a chosen range.
struct StatisticsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @State private var from = Calendar.current.date(byAdding: .month, value: -1, to: Date())!
    @State private var to = Date()
    @State private var allTime = true

    var body: some View {
        let today = LocalDate.today()
        let r = library.history.range(from: allTime ? nil : LocalDate.today(now: from), to: allTime ? today : LocalDate.today(now: to), today: today)
        ThemedList(grouped: true) {
            Section {
                Toggle("All time", isOn: $allTime)
                if !allTime { DatePicker("From", selection: $from, displayedComponents: .date); DatePicker("To", selection: $to, displayedComponents: .date) }
            }
            Section("Totals") {
                LabeledContent("Listening time", value: "\(r.minutes / 60) h \(r.minutes % 60) min")
                LabeledContent("Plays", value: "\(r.plays)")
                LabeledContent("Songs", value: "\(r.uniqueTracks)")
                LabeledContent("Artists", value: "\(r.uniqueArtists)")
                LabeledContent("Albums", value: "\(r.uniqueAlbums)")
                LabeledContent("Days with music", value: "\(r.activeDays)")
                LabeledContent("Seamless loop passes", value: "\(library.history.records.filter { $0.loopPass > 0 }.count)")
            }
            Section("Most played songs") { ForEach(Array(r.topTracks.enumerated()), id: \.offset) { _, t in LabeledContent(t.label, value: "\(t.plays)") } }
            Section("Top artists") { ForEach(Array(r.topArtists.enumerated()), id: \.offset) { _, t in LabeledContent(t.label, value: "\(t.ms / 60_000) min") } }
            Section("Hours") { HourChart(hours: r.hourlyMs).frame(height: 90) }
        }
        .navigationTitle("Statistics")
    }
}

struct YearCompareView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        let years = library.history.years
        let today = LocalDate.today()
        ThemedList(grouped: true) {
            if years.count >= 2 {
                let b = library.history.recap(.year, anyDay: LocalDate(years[0], 6, 1), today: today)
                let a = library.history.recap(.year, anyDay: LocalDate(years[1], 6, 1), today: today)
                Section("\(years[1]) → \(years[0])") {
                    LabeledContent("Minutes", value: "\(a.minutes) → \(b.minutes)")
                    LabeledContent("Artists", value: "\(a.uniqueArtists) → \(b.uniqueArtists)")
                    LabeledContent("New artists", value: "\(a.newArtists.count) → \(b.newArtists.count)")
                    LabeledContent("Favourite artist", value: "\(a.topArtists.first?.label ?? "–") → \(b.topArtists.first?.label ?? "–")")
                }
                Section("Songs that defined \(years[0])") { ForEach(Array(b.topTracks.prefix(5).enumerated()), id: \.offset) { _, t in Text(t.label) } }
                Section("Songs that defined \(years[1])") { ForEach(Array(a.topTracks.prefix(5).enumerated()), id: \.offset) { _, t in Text(t.label) } }
            }
        }
        .navigationTitle("Compare Years")
    }
}

/// The 54 achievements with progress and unlock dates.
struct AchievementsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        let _ = library.historyVersion
        let states = library.achievementStates()
        ThemedList(grouped: true) {
            Section { Text("\(states.filter(\.unlocked).count) of \(states.count) unlocked").font(.headline) }
            ForEach(AchievementCategory.allCases, id: \.self) { c in
                let items = states.filter { $0.def.category == c }
                if !items.isEmpty {
                    Section(c.title) {
                        ForEach(items) { a in
                            HStack(spacing: 14) {
                                MedalView(state: a).frame(width: 46, height: 46)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(a.def.title).font(.subheadline.weight(.semibold))
                                    Text(a.def.description).font(.caption).foregroundStyle(Theme.secondaryText)
                                    if let d = a.unlockedAt { Text("Unlocked \(d.description)").font(.caption2).foregroundStyle(Theme.accent) }
                                    else { ProgressView(value: Double(a.fraction)).tint(Color(hex: MedalArt.hue(c))); Text("\(a.progress) / \(a.def.target)").font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText) }
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .navigationTitle("Achievements")
    }
}

struct MedalView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let state: AchievementState
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            for op in MedalArt.outline(state.def.category, size: Double(size.width)) {
                switch op {
                case .moveTo(let x, let y): p.move(to: CGPoint(x: x, y: y))
                case .lineTo(let x, let y): p.addLine(to: CGPoint(x: x, y: y))
                case .quadTo(let cx, let cy, let x, let y): p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
                case .close: p.closeSubpath()
                case .circle(let cx, let cy, let r): p.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
                case .roundRect(let l, let t, let r, let b, let rad): p.addRoundedRect(in: CGRect(x: l, y: t, width: r - l, height: b - t), cornerSize: CGSize(width: rad, height: rad))
                }
            }
            let hue = MedalArt.hue(state.def.category)
            if state.unlocked {
                ctx.fill(p, with: .linearGradient(Gradient(colors: [Color(hex: MedalArt.lighten(hue)), Color(hex: hue)]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            } else {
                ctx.fill(p, with: .color(Theme.surface.opacity(2)))
                ctx.stroke(p, with: .color(Color(hex: hue).opacity(0.5)), lineWidth: 1.5)
            }
            let label = Text(MedalArt.short(state.def.target)).font(.system(size: size.width * 0.26, weight: .heavy)).foregroundColor(state.unlocked ? .white : Theme.secondaryText)
            ctx.draw(label, at: CGPoint(x: size.width / 2, y: size.height / 2))
        }
        .accessibilityHidden(true)
    }
}
