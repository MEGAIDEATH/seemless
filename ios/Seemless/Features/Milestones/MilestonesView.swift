import SwiftUI
import SeemlessCore

/// All milestones: what is closest, then the whole collection, series by series, and what was earned
/// under the goals of earlier versions.
struct MilestonesView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var collections: PersonalCollections
    @State private var filter = Filter.all
    @State private var shown: MilestoneState?

    enum Filter: String, CaseIterable { case all = "All", reached = "Reached", open = "To Go" }

    var body: some View {
        let states = collections.milestones, reached = states.filter(\.reached)
        let earlier = Milestones.earlier(library.store.milestones)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(reached.isEmpty ? "Keep listening: your first badge is on its way." : "\(reached.count) of \(states.count) reached")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
                    .accessibilityIdentifier("milestones.summary")
                Picker("Show", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).padding(16)
                    .accessibilityIdentifier("milestones.filter")
                if filter == .reached {
                    grid(reached.sorted { a, b in a.reachedOn! != b.reachedOn! ? a.reachedOn! > b.reachedOn! : a.milestone.target > b.milestone.target })
                    if reached.isEmpty { Text("Nothing reached yet.").foregroundStyle(Theme.secondaryText).padding(16) }
                } else {
                    let next = Milestones.next(states).filter { $0.progress > 0 }.prefix(3)
                    if !next.isEmpty {
                        HomeSectionTitle(title: "Almost There")
                        VStack(spacing: 10) { ForEach(Array(next)) { s in Button { shown = s } label: { MilestoneProgressRow(state: s) }.buttonStyle(.plain) } }
                            .padding(.horizontal, 16)
                    }
                    ForEach(MilestoneSeries.allCases, id: \.self) { series in
                        let list = states.filter { $0.milestone.series == series && (filter == .all || !$0.reached) }
                        if !list.isEmpty {
                            HomeSectionTitle(title: series.title, subtitle: series.explanation)
                            grid(list)
                        }
                    }
                }
                if filter != .open, !earlier.isEmpty {
                    HomeSectionTitle(title: "Earned Earlier", subtitle: "From before the goals changed. They stay yours.")
                    RowGroup {
                        ForEach(earlier) { e in
                            HStack {
                                Image(systemName: "seal.fill").foregroundStyle(Theme.accent).frame(width: 24)
                                Text(e.title)
                                Spacer()
                                Text(e.reachedOn.long).font(.subheadline).foregroundStyle(Theme.secondaryText)
                            }
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Text("Your library has \(library.tracks.count) songs. Its size does not count here: a song counts when you listen to at least 30 seconds or half of it, and repetitions made by a loop do not.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).padding(16)
                    .accessibilityIdentifier("milestones.note")
            }
            .sectionMove(filter)
            .padding(.bottom, 16)
        }
        .themedBackground()
        .navigationTitle("Milestones")
        .sheet(item: $shown) { MilestoneDetail(state: $0) }
    }

    private func grid(_ list: [MilestoneState]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)], spacing: 22) {
            ForEach(list) { s in
                Button { shown = s } label: { MilestoneCell(state: s) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("milestone.\(s.id)")
            }
        }
        .padding(.horizontal, 16)
    }
}

struct MilestoneProgressRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let state: MilestoneState
    var body: some View {
        HStack(spacing: 14) {
            MilestoneBadge(milestone: state.milestone, reached: state.reached, size: 58).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(state.milestone.label).font(.headline)
                ProgressView(value: state.fraction).tint(Theme.accent)
                Text("\(Milestones.format(state.progress)) of \(state.milestone.number)").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(12)
        .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// One milestone, large. Also what appears when one was just reached.
struct MilestoneDetail: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: MilestoneState
    var justReached = false
    @State private var arrived = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if justReached { Text("MILESTONE REACHED").font(.caption.weight(.heavy)).tracking(1.5).foregroundStyle(Theme.accent) }
                    MilestoneBadge(milestone: state.milestone, reached: state.reached, size: 240)
                        .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
                        .rotation3DEffect(.degrees(arrived || reduceMotion || !justReached ? 0 : -160), axis: (x: 0.1, y: 1, z: 0))
                        .scaleEffect(arrived || reduceMotion || !justReached ? 1 : 0.4)
                        .opacity(arrived || !justReached ? 1 : 0)
                        .padding(.vertical, 18)
                    Text(state.milestone.label).font(.title.weight(.bold)).multilineTextAlignment(.center)
                    Text(state.milestone.series.title).font(.headline).foregroundStyle(Theme.secondaryText)
                    Text(state.milestone.series.explanation).multilineTextAlignment(.center).padding(.horizontal, 24)
                    if let d = state.reachedOn { Text("Reached \(d.long)").foregroundStyle(Theme.secondaryText) }
                    else {
                        VStack(spacing: 6) {
                            ProgressView(value: state.fraction).tint(Theme.accent)
                            Text("\(Milestones.format(state.progress)) of \(state.milestone.number)").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.horizontal, 48)
                    }
                    if state.milestone.series == .time { Text("That is \(Milestones.format(state.milestone.target / 60)) hours of music.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            .themedBackground()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                guard justReached else { return }
                withAnimation(reduceMotion ? .easeIn(duration: 0.3) : .spring(response: 0.9, dampingFraction: 0.6)) { arrived = true }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        .presentationDetents([.large])
    }
}

/// Account's "Your Milestones": large cards side by side.
struct MilestoneShelf: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var collections: PersonalCollections
    @State private var shown: MilestoneState?
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(Milestones.featured(collections.milestones)) { s in
                    Button { shown = s } label: {
                        VStack(spacing: 4) {
                            MilestoneBadge(milestone: s.milestone, reached: s.reached, size: 150).padding(.bottom, 14).accessibilityHidden(true)
                            Text(s.milestone.series.title).font(.subheadline.weight(.semibold))
                            if let d = s.reachedOn { Text("Reached \(d.long)").font(.subheadline).foregroundStyle(Theme.secondaryText) }
                            else {
                                Text("\(Milestones.format(s.progress)) of \(s.milestone.number)").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                                ProgressView(value: s.fraction).tint(Theme.accent).frame(width: 120)
                            }
                        }
                        .padding(.vertical, 24).frame(width: 206)
                        .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(s.milestone.label + (s.reachedOn.map { ", reached \($0.long)" } ?? ", \(Int(s.fraction * 100)) percent done"))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .sheet(item: $shown) { MilestoneDetail(state: $0) }
    }
}

/// Shown over any page when milestones are reached; a tap opens the badge.
struct MilestoneNotice: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var collections: PersonalCollections
    @State private var opened: MilestoneState?
    var body: some View {
        Group {
            if let s = collections.celebrating.first {
                Button { opened = s; collections.celebrating.removeAll() } label: {
                    HStack(spacing: 14) {
                        MilestoneBadge(milestone: s.milestone, reached: true, size: 58).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Milestone Reached").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                            Text(s.milestone.label).font(.headline)
                            Text(collections.celebrating.count > 1 ? "\(s.milestone.series.title) and \(collections.celebrating.count - 1) more" : s.milestone.series.title)
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("milestone.notice")
                .transition(.opacity.combined(with: .scale(scale: 0.95))) // never slides across the navigation bar
                .task(id: s.id) { try? await Task.sleep(nanoseconds: 6_000_000_000); if !Task.isCancelled { collections.celebrating.removeAll() } }
            }
        }
        // below the navigation bar: over it, the notice would take the taps meant for Back
        .padding(.top, 52)
        .animation(.spring(), value: collections.celebrating.map(\.id))
        .sheet(item: $opened) { MilestoneDetail(state: $0, justReached: true) }
    }
}
