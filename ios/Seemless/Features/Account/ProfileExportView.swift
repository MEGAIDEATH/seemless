import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// Account › Export My Seemless Profile: everything personal in one file, to keep or to take to another
/// iPhone (also one with a different Apple Account). The file is a backup, so importing shows the same
/// preview and never erases anything without asking.
struct ProfileExportView: View {
    static let protectedType = UTType(exportedAs: "io.github.megaideath.seemless.profile", conformingTo: .data)
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var collections: PersonalCollections
    @ObservedObject var service: BackupService
    @State private var includeAudio = false
    @State private var protect = false
    @State private var password = ""
    @State private var repeated = ""
    @State private var estimate: LibraryBackup.Estimate?
    @State private var picking = false
    @State private var shared: ShareItem?

    private var reached: Int { collections.milestones.filter(\.reached).count }

    var body: some View {
        ThemedForm {
            Section {
                HStack(spacing: 14) {
                    ProfileAvatar(size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.settings.profileName ?? "Your Profile").font(.headline)
                        Text("\(library.tracks.count) songs · \(library.playlists.count) playlists · \(library.history.records.count) listens").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
                item("person.crop.circle", "Name, picture, settings and appearance")
                item("music.note.list", "Playlists with pictures and order, favourites, followed artists, smart playlists, Rotation")
                item("chart.bar", "All listens, statistics, monthly and yearly Replays")
                item("rosette", "\(reached) milestone\(reached == 1 ? "" : "s") reached, and progress to the others")
                item("infinity", "Saved loops, edited song information and artwork")
            } header: { Text("Included") } footer: { Text("Passwords and tokens for Last.fm, ListenBrainz and Apify are never included.") }
            Section {
                Toggle("Include music files", isOn: $includeAudio).accessibilityIdentifier("profile.audio")
                if let e = estimate {
                    LabeledContent("Estimated size", value: ByteCountFormatter.string(fromByteCount: Int64(e.withoutAudio + (includeAudio ? e.audio : 0)), countStyle: .file)).accessibilityIdentifier("profile.size")
                }
                Toggle("Protect with a password", isOn: $protect).accessibilityIdentifier("profile.protect")
                if protect {
                    SecureField("Password", text: $password).textContentType(.newPassword).accessibilityIdentifier("profile.password")
                    SecureField("Repeat password", text: $repeated).textContentType(.newPassword).accessibilityIdentifier("profile.password2")
                }
            } footer: {
                if protect { Text(password.isEmpty || password.count >= 8 ? (repeated.isEmpty || repeated == password ? "The password is not stored anywhere. Without it the file cannot be opened." : "The passwords are different.") : "Use at least 8 characters.") }
                else if !includeAudio { Text("Without music files, the other iPhone matches songs it has and lists the others as not on it.") }
            }
            Section {
                Button { export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .disabled(service.isWorking || (protect && (password.count < 8 || password != repeated)))
                    .accessibilityIdentifier("profile.export")
                Button { picking = true } label: { Label("Import a Profile…", systemImage: "square.and.arrow.down") }
                    .disabled(service.isWorking).accessibilityIdentifier("profile.import")
            }
            status
        }
        .navigationTitle("Export Profile")
        .navigationBarTitleDisplayMode(.inline)
        .settingsHelp([SettingsHelp.backup])
        .onAppear {
            guard estimate == nil else { return }
            let s = service
            DispatchQueue.global(qos: .utility).async { let e = s.estimate(); DispatchQueue.main.async { estimate = e } }
        }
        .sheet(item: $shared) { ShareSheet(items: [$0.url]) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, Self.protectedType]) { r in
            guard case .success(let url) = r else { return }
            service.inspect(url) { if case .success(let i) = $0 { service.pendingInspection = i } }
        }
    }

    private func export() {
        service.backUp(includeAudio: includeAudio, profile: true, password: protect ? password : nil) { u in
            password = ""; repeated = ""
            if let u { shared = ShareItem(url: u) }
        }
    }

    private func item(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).font(.subheadline) } icon: { Image(systemName: symbol).foregroundStyle(Theme.accent) }
    }

    @ViewBuilder private var status: some View {
        switch service.phase {
        case .idle: EmptyView()
        case .working(let s, let f):
            Section {
                if let f { ProgressView(s, value: f) } else { ProgressView(s) }
                Button("Stop", role: .destructive) { service.cancel() }
            }
        case .done(let s): Section { Label(s, systemImage: "checkmark.circle").font(.subheadline) }
        case .failed(let s): Section { Label(s, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.orange) }
        }
    }
}
