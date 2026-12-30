import SwiftUI
import SeemlessCore

/// New or edited smart playlist. A cover made from the songs that match, the rules as cards, and the songs below, all
/// changing as rules are chosen. Every rule is picked from tiles, menus and the library itself; only the name is typed,
/// and it has a suggestion.
struct SmartPlaylistEditor: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable { let id = UUID(); var rule: SmartRule }
    private enum Picking: Identifiable {
        case tiles, value(SmartField, SmartOp, UUID?)
        var id: String { if case .value(let f, _, let row) = self { return f.rawValue + (row?.uuidString ?? "") }; return "tiles" }
    }

    @State private var base: SmartPlaylist
    @State private var rows: [Row]
    @State private var picking: Picking?
    @State private var facts: [TrackFacts]?
    @State private var matches: [Track] = []
    @State private var counted = false
    @State private var tint: Color?

    init(playlist: SmartPlaylist) {
        _base = State(initialValue: playlist)
        _rows = State(initialValue: playlist.rules.map { Row(rule: $0) })
    }

    /// The playlist as it stands.
    private var current: SmartPlaylist { var p = base; p.rules = rows.map(\.rule); return p.settled }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    if rows.isEmpty { firstRule } else { rules }
                    if !rows.isEmpty { order; preview }
                }
                .padding(.horizontal, 16).padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(alignment: .top) { wash }
            .themedBackground()
            .navigationTitle(library.smartPlaylists.contains { $0.id == base.id } ? "Edit Smart Playlist" : "New Smart Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.fontWeight(.semibold).disabled(rows.isEmpty).accessibilityIdentifier("smart.save")
                }
            }
            .task(id: current) { await count() }
            .task(id: covers.first) { await loadTint() }
            .interactiveDismissDisabled(!rows.isEmpty)
            .sheet(item: $picking) { p in sheet(p).environmentObject(library) }
        }
        .tint(Theme.accent)
    }

    private func save() {
        var p = current
        let typed = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        p.name = typed.isEmpty ? p.suggestedName : typed
        library.saveSmartPlaylist(p)
        dismiss()
    }

    // MARK: the top

    /// Up to four different covers of the songs that match.
    private var covers: [UUID] {
        var out: [UUID] = [], seen = Set<String>()
        for t in matches {
            guard let a = library.index.album(of: t.id), let art = a.artworkTrackId, seen.insert(a.id.raw).inserted else { continue }
            out.append(art)
            if out.count == 4 { break }
        }
        return out
    }

    private var wash: some View {
        LinearGradient(colors: [(tint ?? Theme.accent).opacity(Theme.isDark ? 0.5 : 0.3), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: 460).ignoresSafeArea(edges: .top).allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.5), value: tint)
    }

    private var header: some View {
        VStack(spacing: 14) {
            SmartCover(covers: covers, tint: tint ?? Theme.accent)
                .frame(width: 190, height: 190)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            TextField(rows.isEmpty ? "Name" : current.suggestedName, text: $base.name)
                .font(.title2.weight(.bold)).multilineTextAlignment(.center).submitLabel(.done)
                .accessibilityLabel("Name").accessibilityIdentifier("smart.name")
            if !rows.isEmpty {
                Text(length).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("smart.count")
            }
        }
        .padding(.top, 12)
    }

    private var length: String {
        guard counted else { return " " }
        if matches.isEmpty { return "No songs match yet" }
        return AlbumFacts.length(count: matches.count, durationMs: matches.reduce(0) { $0 + $1.durationMs })
    }

    // MARK: rules

    private var firstRule: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start with an Idea").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { ForEach(SmartIdea.all) { i in SmartIdeaCard(idea: i) { start(i) } } }.padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)
            Text("Or Pick the First Rule").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.top, 6)
            SmartFieldTiles { choose($0) }
        }
    }

    private var rules: some View {
        VStack(spacing: 0) {
            if rows.count > 1 {
                Picker("Songs that match", selection: $base.matchAll) { Text("Match all rules").tag(true); Text("Match any rule").tag(false) }
                    .pickerStyle(.segmented).padding(.bottom, 14).accessibilityIdentifier("smart.match")
            }
            ForEach(rows) { row in
                if row.id != rows.first?.id {
                    Text(base.matchAll ? "and" : "or").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).padding(.vertical, 6)
                }
                SmartRuleCard(rule: row.rule, numbers: numbers(row.rule),
                              set: { set(row.id, $0) },
                              pick: { picking = .value(row.rule.field, row.rule.op, row.id) },
                              remove: { withAnimation(.snappyOrDefault) { rows.removeAll { $0.id == row.id } } })
            }
            Button { picking = .tiles } label: {
                Label("Add a Rule", systemImage: "plus").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accent).padding(.top, 14)
            .accessibilityIdentifier("smart.addRule")
        }
    }

    private func start(_ i: SmartIdea) {
        if base.name.trimmingCharacters(in: .whitespaces).isEmpty { base.name = i.name }
        base.matchAll = true; base.sort = i.sort; base.limit = i.limit
        withAnimation(.snappyOrDefault) { rows = i.rules.map { Row(rule: $0) } }
    }

    private func set(_ id: UUID, _ rule: SmartRule) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].rule = rule
    }

    /// The sample rates and bit depths are those the songs have.
    private func numbers(_ r: SmartRule) -> [Int] {
        guard r.field.kind == .number else { return [] }
        return r.field.numbers(present: SmartChoices.numbers(r.field, in: library.tracks), current: r.values.compactMap(Int.init))
    }

    /// A tile was tapped: rules on names go on to the library's own names, the others are ready at once.
    private func choose(_ f: SmartField) {
        let r = SmartRule.start(f)
        if r.isOpen { picking = .value(f, r.op, nil) } else { withAnimation(.snappyOrDefault) { rows.append(Row(rule: r)) } }
    }

    @ViewBuilder private func sheet(_ p: Picking) -> some View {
        switch p {
        case .tiles:
            SmartAddSheet { rule in withAnimation(.snappyOrDefault) { rows.append(Row(rule: rule)) }; picking = nil }
        case .value(let f, let op, let row):
            NavigationStack {
                SmartValueList(field: f, op: op, chosen: rows.first { $0.id == row }?.rule.values ?? []) { rule in
                    if let row { set(row, rule) } else { withAnimation(.snappyOrDefault) { rows.append(Row(rule: rule)) } }
                    picking = nil
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picking = nil } } }
            }
        }
    }

    // MARK: order and songs

    private var order: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Order")
                Spacer()
                Menu {
                    Picker("Order", selection: $base.sort) { ForEach(SmartSort.allCases, id: \.self) { Text($0.label).tag($0) } }
                } label: { SmartChip(text: base.sort.label) }
                .accessibilityIdentifier("smart.order")
            }
            .padding(.vertical, 8)
            Divider()
            HStack {
                Text("How Many")
                Spacer()
                Menu {
                    Picker("How Many", selection: $base.limit) { ForEach(limits, id: \.self) { Text(limitLabel($0)).tag($0) } }
                } label: { SmartChip(text: limitLabel(base.limit)) }
                .accessibilityIdentifier("smart.limit")
            }
            .padding(.vertical, 8)
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
    }
    private var limits: [Int] { Array(Set([0, 10, 25, 50, 100, 200, 500, base.limit])).sorted() }
    private func limitLabel(_ n: Int) -> String { n == 0 ? "Every Song" : "First \(n)" }

    @ViewBuilder private var preview: some View {
        if !matches.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Songs in It Now").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                ForEach(matches.prefix(8)) { t in
                    HStack(spacing: 12) {
                        ArtworkImage(trackId: t.id, size: 44, corner: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).lineLimit(1)
                            Text(t.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                if matches.count > 8 { Text("and \(matches.count - 8) more").font(.subheadline).foregroundStyle(Theme.secondaryText) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: work

    private func count() async {
        let p = current
        guard !rows.isEmpty else { matches = []; counted = false; return }
        if facts == nil { facts = library.tracks.map(library.facts) }
        let all = facts ?? [], now = Int64(Date().timeIntervalSince1970 * 1000)
        // a rule that waits for its value asks for nothing: the other rules count
        let nothing = p.rules.isEmpty
        let ids = nothing ? [] : await Task.detached(priority: .userInitiated) { SmartPlaylists.evaluate(p, all, now: now).map(\.id) }.value
        guard !Task.isCancelled else { return }
        let found = ids.compactMap { library.track($0) }
        withAnimation(.easeInOut(duration: 0.25)) { matches = found; counted = true }
    }

    private func loadTint() async {
        guard let id = covers.first else { tint = nil; return }
        let store = library.artworkStore
        let c = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
        guard !Task.isCancelled else { return }
        tint = c.map { Color($0) }
    }
}

private extension Animation {
    static var snappyOrDefault: Animation { .spring(response: 0.35, dampingFraction: 0.85) }
}

/// The covers of up to four albums, or a drawing in the page's colour while there are none.
struct SmartCover: View {
    let covers: [UUID]
    let tint: Color
    var icon = "wand.and.stars"
    /// The sign stays in the corner of the covers.
    var signed = true
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if covers.isEmpty {
                LinearGradient(colors: [tint, tint.mix(.black, 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: icon).font(.system(size: 64, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if covers.count < 4 {
                ArtworkImage(trackId: covers[0], corner: 0)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { ArtworkImage(trackId: covers[0], corner: 0); ArtworkImage(trackId: covers[1], corner: 0) }
                    HStack(spacing: 0) { ArtworkImage(trackId: covers[2], corner: 0); ArtworkImage(trackId: covers[3], corner: 0) }
                }
            }
            if signed, !covers.isEmpty {
                Image(systemName: icon).font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.55))).padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A value that opens a menu or a list when tapped.
private struct SmartChip: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let text: String
    var strong = false
    var body: some View {
        HStack(spacing: 5) {
            Text(text).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(strong ? Color.white : Theme.accent)
        .padding(.horizontal, 12).frame(minHeight: 34)
        .background(Capsule().fill(strong ? Theme.accent.mix(.black, 0.15) : Theme.accent.opacity(0.14)))
        .contentShape(Capsule())
    }
}

/// One rule: what it is about, its condition and its value, each changed with a tap.
private struct SmartRuleCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let rule: SmartRule
    let numbers: [Int]
    let set: (SmartRule) -> Void
    let pick: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SmartIcon(field: rule.field, size: 40)
            VStack(alignment: .leading, spacing: 10) {
                Text(rule.field.name).font(.headline).frame(minHeight: 40)
                controls
            }
            Spacer(minLength: 0)
            Button(action: remove) {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.secondaryText).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Remove rule \(rule.sentence)").accessibilityIdentifier("smart.remove.\(rule.field.rawValue)")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
    }

    @ViewBuilder private var controls: some View {
        switch rule.field.kind {
        case .flag: answers
        case .text:
            VStack(alignment: .leading, spacing: 8) {
                conditions
                Button(action: pick) { SmartChip(text: rule.isOpen ? "Choose" : rule.valueText, strong: true) }.buttonStyle(.plain).accessibilityIdentifier("smart.value.\(rule.field.rawValue)")
            }
        case .choice:
            VStack(alignment: .leading, spacing: 8) {
                conditions
                several(LoopState.allCases.map(\.rawValue))
            }
        case .number:
            if rule.takesSeveral {
                VStack(alignment: .leading, spacing: 8) { conditions; several(numbers.map(String.init)) }
            } else if rule.field == .rating {
                VStack(alignment: .leading, spacing: 8) { conditions; stars }
            } else {
                HStack(spacing: 8) {
                    conditions
                    Menu {
                        Picker("Value", selection: value) { ForEach(numbers, id: \.self) { Text(rule.field.valueLabel(String($0))).tag(String($0)) } }
                    } label: { SmartChip(text: rule.field.valueLabel(rule.value), strong: true) }
                    .accessibilityIdentifier("smart.value.\(rule.field.rawValue)")
                    if ago { Text("ago").font(.subheadline).foregroundStyle(Theme.secondaryText) }
                }
            }
        }
    }

    private var ago: Bool { (rule.field == .addedDaysAgo || rule.field == .playedDaysAgo) && rule.op != .lte }
    private var value: Binding<String> { Binding(get: { rule.value }, set: { v in var r = rule; r.value = v; set(r) }) }

    private var conditions: some View {
        Menu {
            Picker("Condition", selection: Binding(get: { rule.op }, set: { set(rule.asking($0)) })) {
                ForEach(rule.field.ops(with: rule.op), id: \.self) { Text(rule.field.phrase($0)).tag($0) }
            }
        } label: { SmartChip(text: rule.field.phrase(rule.op)) }
        .accessibilityIdentifier("smart.condition.\(rule.field.rawValue)")
    }

    /// Values side by side, as many of them on as the user likes.
    private func several(_ all: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(all, id: \.self) { v in
                    let on = rule.values.contains(v), label: String = rule.field.valueLabel(v)
                    Button { set(rule.toggling(v)) } label: {
                        Text(label).font(.subheadline.weight(.semibold)).lineLimit(1)
                            .foregroundStyle(on ? Color.white : Theme.accent)
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .background(Capsule().fill(on ? Theme.accent.mix(.black, 0.15) : Theme.accent.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("smart.pick.\(rule.field.rawValue).\(v)")
                }
            }
        }
    }

    private var answers: some View {
        Picker("Value", selection: Binding(get: { rule.isYes }, set: { yes in set(SmartRule(rule.field, .is, yes ? "true" : "false")) })) {
            Text(rule.field.answer(true)).tag(true)
            Text(rule.field.answer(false)).tag(false)
        }
        .pickerStyle(.segmented)
    }

    private var stars: some View {
        let n = Int(rule.value) ?? 0
        return HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { i in
                // the first star, tapped again, stands for no stars
                Button { var r = rule; r.value = String(i == 1 && n == 1 ? 0 : i); set(r) } label: {
                    Image(systemName: i <= n ? "star.fill" : "star").font(.title3).foregroundStyle(i <= n ? Color.yellow : Theme.secondaryText).frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(rule.field.valueLabel(String(i)))
            }
        }
    }
}

/// The picture of a rule: a sign in its own colour.
private struct SmartIcon: View {
    let field: SmartField
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: field.icon).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(LinearGradient(colors: [field.color, field.color.mix(.black, 0.3)], startPoint: .top, endPoint: .bottom)))
            .accessibilityHidden(true)
    }
}

/// A ready-made start, in the colour of its first rule.
private struct SmartIdeaCard: View {
    let idea: SmartIdea
    let action: () -> Void
    var body: some View {
        let field = idea.rules[0].field
        Button(action: action) {
            VStack(alignment: .leading) {
                Image(systemName: field.icon).font(.title2.weight(.semibold))
                Spacer(minLength: 12)
                Text(idea.name).font(.headline).multilineTextAlignment(.leading).lineLimit(3)
            }
            .foregroundStyle(.white).padding(14)
            .frame(width: 150, alignment: .leading).frame(minHeight: 130)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(LinearGradient(colors: [field.color, field.color.mix(.black, 0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        }
        .buttonStyle(.plain).accessibilityLabel(idea.name).accessibilityIdentifier("smart.idea.\(idea.name)")
    }
}

/// Every rule there is, in three groups.
private struct SmartFieldTiles: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let choose: (SmartField) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(SmartGroup.allCases, id: \.self) { g in
                VStack(alignment: .leading, spacing: 10) {
                    Text(g.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        ForEach(g.fields, id: \.self) { f in tile(f) }
                    }
                }
            }
        }
    }
    private func tile(_ f: SmartField) -> some View {
        Button { choose(f) } label: {
            HStack(spacing: 10) {
                SmartIcon(field: f)
                Text(f.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(f.name).accessibilityIdentifier("smart.field.\(f.rawValue)")
    }
}

/// "Add a Rule": the tiles, and for artists, albums, genres … the names in the library.
private struct SmartAddSheet: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var naming: SmartField?
    let add: (SmartRule) -> Void
    var body: some View {
        NavigationStack {
            ScrollView {
                SmartFieldTiles { f in
                    let r = SmartRule.start(f)
                    if r.isOpen { naming = f } else { add(r) }
                }
                .padding(16)
            }
            .themedBackground()
            .navigationTitle("Add a Rule").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                if let naming { SmartValueList(field: naming, op: .is, chosen: [], done: add) }
            }
        }
        .presentationDetents([.large])
    }
}

/// The artists, albums, genres, titles or formats in the library, to choose one or several. A part of a name can be searched for
/// and taken as it is, for "contains".
private struct SmartValueList: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let field: SmartField
    let op: SmartOp
    let done: (SmartRule) -> Void
    @State private var chosen: [String]
    @State private var choices: [SmartChoice]?
    @State private var query = ""

    init(field: SmartField, op: SmartOp, chosen: [String], done: @escaping (SmartRule) -> Void) {
        self.field = field; self.op = op; self.done = done
        _chosen = State(initialValue: chosen.filter { !$0.isEmpty })
    }

    private func isChosen(_ v: String) -> Bool { let k = TextKey.fold(v); return chosen.contains { TextKey.fold($0) == k } }
    private func toggle(_ v: String) {
        let k = TextKey.fold(v)
        if isChosen(v) { chosen.removeAll { TextKey.fold($0) == k } } else { chosen.append(v) }
    }
    /// Parts of names chosen earlier, which are no names of their own.
    private var parts: [String] {
        guard let choices, query.isEmpty else { return [] }
        let names = Set(choices.map { TextKey.fold($0.value) })
        return chosen.filter { !names.contains(TextKey.fold($0)) }
    }

    private var shown: [SmartChoice] {
        let q = TextKey.fold(query)
        guard !q.isEmpty else { return choices ?? [] }
        return (choices ?? []).filter { TextKey.fold($0.value).contains(q) }
    }

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespaces)
        ThemedList {
            if !words.isEmpty, field != .format {
                Button { done(SmartRule(field, op == .notContains || op == .isNot ? .notContains : .contains, words)) } label: {
                    Label("Everything with “\(words)” in the \(field.name.lowercased())", systemImage: "text.magnifyingglass")
                }
                .accessibilityIdentifier("smart.contains")
            }
            ForEach(parts, id: \.self) { v in
                Button { toggle(v) } label: { HStack { Text("“\(v)”"); Spacer(); check(true) }.contentShape(Rectangle()) }.buttonStyle(.plain)
            }
            ForEach(shown) { c in
                Button { toggle(c.value) } label: { row(c) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("smart.choice.\(c.value)")
            }
        }
        .listStyle(.plain)
        .overlay {
            if choices == nil { ProgressView() }
            else if choices?.isEmpty == true { Text("Your songs have no \(field.name.lowercased()) in their tags.").foregroundStyle(Theme.secondaryText).padding() }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: field.name)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { var r = SmartRule(field, op, ""); r.values = chosen; done(r) }
                    .fontWeight(.semibold).disabled(chosen.isEmpty).accessibilityIdentifier("smart.choices.done")
            }
        }
        .task {
            let tracks = library.tracks, f = field
            choices = await Task.detached(priority: .userInitiated) { SmartChoices.of(f, in: tracks) }.value
        }
    }

    private var title: String { chosen.isEmpty ? "Choose \(field.name)s" : "\(chosen.count) Chosen" }

    private func check(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.accent : Theme.secondaryText)
    }

    private func row(_ c: SmartChoice) -> some View {
        HStack(spacing: 12) {
            if field == .genre || field == .format { SmartIcon(field: field, size: 44) }
            else { ArtworkImage(trackId: c.trackId, size: 44, corner: field == .artist ? 22 : 6) }
            VStack(alignment: .leading, spacing: 1) {
                Text(c.value).lineLimit(1)
                Text("\(c.songs) song\(c.songs == 1 ? "" : "s")").font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            check(isChosen(c.value))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityAddTraits(isChosen(c.value) ? .isSelected : [])
    }
}

private extension SmartField {
    var icon: String {
        switch self {
        case .artist: return "music.mic"; case .album: return "square.stack.fill"; case .genre: return "guitars.fill"; case .title: return "music.note"
        case .favorite: return "heart.fill"; case .rating: return "star.fill"; case .playCount: return "play.fill"; case .playedDaysAgo: return "clock.fill"
        case .neverPlayed: return "sparkles"; case .skipCount: return "forward.fill"; case .disliked: return "hand.thumbsdown.fill"
        case .addedDaysAgo: return "calendar"; case .format: return "doc.fill"; case .sampleRate: return "waveform"; case .bitDepth: return "slider.vertical.3"
        case .hasArtwork: return "photo.fill"; case .hasLyrics: return "quote.bubble.fill"; case .loopStatus: return "infinity"
        }
    }
    var color: Color {
        switch self {
        case .artist: return .pink; case .album: return .purple; case .genre: return .orange; case .title: return .blue
        case .favorite: return .red; case .rating: return Color(hex: 0xE0A000); case .playCount: return .green; case .playedDaysAgo: return .teal
        case .neverPlayed: return .indigo; case .skipCount: return .brown; case .disliked: return .gray
        case .addedDaysAgo: return .cyan; case .format: return .blue; case .sampleRate: return .mint; case .bitDepth: return .green
        case .hasArtwork: return .purple; case .hasLyrics: return .orange; case .loopStatus: return .pink
        }
    }
}
