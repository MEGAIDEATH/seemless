import SwiftUI
import SeemlessCore

/// The user's own Apify token for the Metadata Fetcher (kept in this iPhone's Keychain).
struct MetadataFetcherSettingsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var fetcher: MetadataFetcherService
    @Environment(\.openURL) private var openURL
    @State private var token = ""
    @State private var confirmRemove = false

    var body: some View {
        ThemedForm {
            Section("Apify token") {
                if fetcher.hasToken {
                    LabeledContent("Token", value: "Saved")
                    Button("Check Token") { Task { await fetcher.checkToken() } }.disabled(fetcher.checkingToken)
                    Button("Remove Token", role: .destructive) { confirmRemove = true }
                } else {
                    SecureField("Paste your token", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("fetcher.token")
                    Button("Save Token") { let t = token; token = ""; Task { await fetcher.setToken(t) } }
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if fetcher.checkingToken { ProgressView() } else if let s = fetcher.tokenStatus { Text(s).font(.footnote).foregroundStyle(Theme.secondaryText) }
            }
            if fetcher.hasToken {
                Section("Use") {
                    LabeledContent("Searches today", value: "\(fetcher.requestsToday) of \(MetadataFetcherService.requestsPerDay)")
                    Button("Clear Saved Results", role: .destructive) { fetcher.clearResults() }
                }
            }
            Section { NavigationLink("About the Metadata Fetcher") { about } }
        }
        .navigationTitle("Metadata Fetcher")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove the Apify token from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Token", role: .destructive) { fetcher.removeToken() }
        } message: { Text("Information you saved into your library stays.") }
    }

    private var about: some View {
        ThemedForm {
            Section("What it does") {
                Text("The Metadata Fetcher looks songs, albums and artists up in the Apple catalogue. It runs the Actor \(MetadataFetcherClient.actorName) on Apify, under your own account.")
                Text("Each search sends the title and artist and your store's country. Audio, lyrics, files and your listening history are never sent.")
            }
            Section("Your token") {
                Text("The token stays in this iPhone's Keychain. It is not part of the app, of backups or of diagnostic reports, so each iPhone needs it once.")
                Text("In the Apify Console, create a token with limited permissions: Run on this Actor only, Restricted access, and access to default run storages.")
                Button("Open Apify's Token Page") { if let u = URL(string: "https://console.apify.com/settings/integrations") { openURL(u) } }
            }
            Section("Limits") {
                Text("A search uses a little of your Apify account's monthly allowance. Results are kept for 30 days, one search runs at a time, and Seemless stops at \(MetadataFetcherService.requestsPerDay) searches a day.")
            }
        }
        .navigationTitle("About the Metadata Fetcher")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// When artist information is downloaded, and downloading it for the whole library.
struct ArtistInfoSettingsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var info: ArtistInfoService
    @State private var confirmAll = false
    @State private var confirmClear = false

    var body: some View {
        let missing = info.missingArtists.count
        ThemedForm {
            Section("Automatic") {
                Toggle("Download Artist Information Automatically", isOn: setting(\.artistInfoAutoDownload)).accessibilityIdentifier("artistInfo.automatic")
                if library.settings.artistInfoAutoDownload {
                    Toggle("When a New Artist Appears", isOn: setting(\.artistInfoForNewArtists)).accessibilityIdentifier("artistInfo.newArtists")
                }
            }
            Section("Your library") {
                LabeledContent("Artists", value: "\(info.libraryArtistCount)")
                LabeledContent("With information", value: "\(info.store.profiles.count)")
                if let b = info.bulk, b.active {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(b.done), total: Double(max(1, b.total)))
                        Text(b.state == .waitingForCool ? "Waiting for the iPhone to cool down · \(b.done) of \(b.total)" : "\(b.done) of \(b.total)")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                    Button("Cancel", role: .cancel) { info.cancelDownloadAll() }.accessibilityIdentifier("artistInfo.cancelAll")
                } else {
                    Button("Download All Artist Information") { confirmAll = true }.disabled(missing == 0).accessibilityIdentifier("artistInfo.downloadAll")
                }
                if let b = info.bulk, !b.active { Text(Self.summary(b)).font(.footnote).foregroundStyle(Theme.secondaryText) }
            }
            Section { Button("Clear Artist Information", role: .destructive) { confirmClear = true }.disabled(info.store.profiles.isEmpty || info.bulk?.active == true) }
        }
        .disabled(!library.settings.onlineMetadata)
        .navigationTitle("Artist Information")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Download information for \(missing) artist\(missing == 1 ? "" : "s")?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Download") { info.downloadAll() }
        } message: { Text(Self.estimate(missing)) }
        .confirmationDialog("Clear the downloaded artist information?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { info.clearAll() }
        }
    }

    private func setting(_ k: WritableKeyPath<PlayerSettings, Bool>) -> Binding<Bool> {
        Binding(get: { library.settings[keyPath: k] }, set: { library.settings[keyPath: k] = $0 })
    }

    /// MusicBrainz allows one question a second and an artist takes about four.
    static func estimate(_ artists: Int) -> String {
        let minutes = Int((Double(artists) * 4 / 60).rounded(.up))
        return "About \(minutes) minute\(minutes == 1 ? "" : "s") while Seemless is open or playing. Artists already downloaded are not asked about again."
    }

    static func summary(_ b: ArtistInfoService.BulkDownload) -> String {
        var s: [String] = []
        switch b.state {
        case .stopped(let why): s.append("Stopped after \(b.done) of \(b.total). \(why)")
        case .cancelled: s.append("Cancelled after \(b.done) of \(b.total).")
        default: s.append("Finished.")
        }
        s.append("\(b.downloaded) downloaded, \(b.notFound) not found, \(b.failed) failed.")
        return s.joined(separator: " ")
    }
}
