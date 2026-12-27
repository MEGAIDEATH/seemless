import SwiftUI
import PhotosUI
import SeemlessCore

/// The local profile's picture: one small JPEG beside the library (never uploaded, not in backups).
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()
    @Published private(set) var image: UIImage?
    private var url: URL?

    /// Called once the library's folder is known.
    func configure(directory: URL) {
        let u = directory.appendingPathComponent("Profile", isDirectory: true).appendingPathComponent("photo.jpg")
        url = u
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let img = (try? Data(contentsOf: u)).flatMap(UIImage.init(data:))
            DispatchQueue.main.async { self?.image = img }
        }
    }

    /// Scales the picture to 512 px, saves it and shows it. Returns false when it cannot be read.
    @discardableResult func setPhoto(_ data: Data) -> Bool {
        guard let url, let src = UIImage(data: data) else { return false }
        let side: CGFloat = 512, scale = side / max(1, min(src.size.width, src.size.height))
        let size = CGSize(width: src.size.width * scale, height: src.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            src.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        guard let jpg = img.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpg.write(to: url, options: .atomic)
            image = img
            return true
        } catch {
            Diagnostics.shared.log.record(.app, "profile picture could not be saved", error: error)
            return false
        }
    }

    func removePhoto() {
        if let url { try? FileManager.default.removeItem(at: url) }
        image = nil
    }
}

/// The round profile picture, or initials when there is none.
struct ProfileAvatar: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var profile = ProfileStore.shared
    @EnvironmentObject var library: LibraryModel
    let size: CGFloat

    var body: some View {
        ZStack {
            if let img = profile.image {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Theme.accent.mix(.white, 0.25), Theme.accent.mix(.black, 0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let initials = Self.initials(library.settings.profileName) {
                    Text(initials).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                } else {
                    Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    static func initials(_ name: String?) -> String? {
        let words = (name ?? "").split(separator: " ").prefix(2)
        let s = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return s.isEmpty ? nil : s
    }
}

/// Account: the local profile, listening statistics, Recap and achievements, Settings and Diagnostics.
/// There is no online account; everything here stays on this iPhone.
struct AccountView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @State private var editing = false
    @StateObject private var stats = AccountStatsModel()

    var body: some View {
        let s = stats.stats ?? .init()
        ScrollView {
            VStack(spacing: 0) {
                header
                HStack(spacing: 12) {
                    StatTile(title: "This Week", value: "\(s.weekMinutes)", unit: "minutes", detail: "\(s.weekPlays) plays")
                    StatTile(title: "All Time", value: "\(s.allMinutes / 60)", unit: "hours", detail: "\(s.allSongs) songs · \(s.allArtists) artists")
                }
                .redacted(reason: stats.stats == nil ? .placeholder : [])
                .padding(.horizontal, 16).padding(.top, 24)
                let top = topArtists
                if !top.isEmpty {
                    HomeSectionTitle(title: "Most Played This Month")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(top) { a in
                                NavigationLink { ArtistDetailView(artistId: a.id) } label: {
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
                HomeSectionTitle(title: "Listening")
                RowGroup {
                    NavigationLink(value: HomeRoute.recap) { AccountRow(icon: "chart.bar", title: "Listening Recap") }
                        .accessibilityIdentifier("account.recap")
                    RowDivider()
                    NavigationLink { StatisticsView() } label: { AccountRow(icon: "chart.xyaxis.line", title: "All-time Statistics") }
                        .accessibilityIdentifier("account.statistics")
                    RowDivider()
                    NavigationLink { AchievementsView() } label: {
                        AccountRow(icon: "rosette", title: "Achievements", value: "\(library.store.achievements.count) of \(Achievements.all.count)")
                    }
                    .accessibilityIdentifier("account.achievements")
                }
                HomeSectionTitle(title: "Seemless")
                RowGroup {
                    NavigationLink(value: HomeRoute.settings) { AccountRow(icon: "gearshape", title: "Settings") }
                        .accessibilityIdentifier("account.settings")
                    RowDivider()
                    NavigationLink { DiagnosticsView() } label: { AccountRow(icon: "stethoscope", title: "Diagnostics") }
                        .accessibilityIdentifier("account.diagnostics")
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editing) { ProfileEditor() }
        .onAppear { stats.refresh(library) }
        .onChange(of: library.historyVersion) { _ in stats.refresh(library) }
    }

    private var header: some View {
        VStack(spacing: 10) {
            ProfileAvatar(size: 120)
            Text(library.settings.profileName?.isEmpty == false ? library.settings.profileName! : "Your Profile")
                .font(.title.weight(.bold)).multilineTextAlignment(.center)
            Button("Edit") { editing = true }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 22).padding(.vertical, 8)
                .foregroundStyle(.white)
                .background(Theme.accent, in: Capsule())
                .accessibilityLabel("Edit Profile")
                .accessibilityIdentifier("account.edit")
        }
        .padding(.top, 12)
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
        .background(themeObserver.palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Rows on one card (put `RowDivider()` between them).
struct RowGroup<Content: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 0) { content }
            .background(themeObserver.palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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

/// Edit Profile: name and picture.
struct ProfileEditor: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var profile = ProfileStore.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var photo: PhotosPickerItem?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    HStack { Spacer(); ProfileAvatar(size: 96); Spacer() }.listRowBackground(Color.clear)
                    PhotosPicker(selection: $photo, matching: .images) { Label("Choose Picture", systemImage: "photo") }
                    if profile.image != nil {
                        Button("Remove Picture", role: .destructive) { profile.removePhoto() }
                    }
                }
                Section("Name") {
                    TextField("Your name", text: $name).textContentType(.name).accessibilityIdentifier("profile.name")
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        library.settings.profileName = n.isEmpty ? nil : n
                        dismiss()
                    }
                }
            }
            .onAppear { name = library.settings.profileName ?? "" }
            .onChange(of: photo) { item in
                guard let item else { return }
                Task { @MainActor in
                    if let d = try? await item.loadTransferable(type: Data.self), profile.setPhoto(d) { return }
                    message = "The picture could not be read."
                }
            }
            .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }
}
