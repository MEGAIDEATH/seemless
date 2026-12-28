import SwiftUI
import SeemlessCore

/// What Seemless does by itself when an artist the user follows releases something.
struct ReleaseSettingsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var releases: ReleaseMonitorService
    @EnvironmentObject var access: AppleMusicAccess
    @Environment(\.openURL) private var openURL

    var body: some View {
        let s = library.settings
        ThemedForm {
            if !s.onlineDiscovery {
                Section { Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true } } footer: { Text("Looking for releases sends the names of the artists you follow to Apple’s catalogue. Nothing else is sent.") }
            }
            Group {
                Section {
                    Toggle("Monitor Followed Artists Automatically", isOn: setting(\.monitorReleases)).accessibilityIdentifier("releases.monitor")
                    Toggle("Notify Me About New Releases", isOn: Binding(get: { library.settings.notifyReleases }, set: { on in Task { @MainActor in await releases.setNotifications(on) } }))
                        .disabled(!s.monitorReleases).accessibilityIdentifier("releases.notify")
                    if releases.notificationsDenied {
                        Button("Allow Notifications in Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
                    }
                }
                if s.monitorReleases {
                    Section {
                        Toggle("Add Releases to My Apple Music Library", isOn: setting(\.autoAddToAppleMusic)).disabled(!access.ready && !s.autoAddToAppleMusic)
                            .accessibilityIdentifier("releases.appleMusic")
                        if !access.ready { NavigationLink("Connect Apple Music") { AppleMusicSettingsView() } }
                    } footer: { Text(access.ready ? "They can then be played in the Apple Music app. No file comes to Seemless." : "This needs a connection to Apple Music.") }
                    Section {
                        Toggle("Download Releases Automatically", isOn: setting(\.autoDownloadReleases)).accessibilityIdentifier("releases.download")
                        if s.autoDownloadReleases {
                            Toggle("Singles", isOn: setting(\.autoDownloadSingles))
                            Toggle("Albums and EPs", isOn: setting(\.autoDownloadAlbums))
                        }
                    } footer: { Text("Full songs are saved when a source that is allowed to give them away offers the release. Most releases of large labels are not offered; they stay in Following.") }
                    Section {
                        LabeledContent("Followed artists", value: "\(library.store.followedArtists.count)")
                        LabeledContent("Last checked", value: releases.monitor.lastRun.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                        Button { Task { await releases.check(all: true) } } label: {
                            HStack { Text(releases.checking ? "Checking…" : "Check Now"); Spacer(); if releases.checking { ProgressView() } }
                        }
                        .disabled(releases.checking || library.store.followedArtists.isEmpty).accessibilityIdentifier("releases.check")
                        if let p = releases.problem { Text(p).font(.footnote).foregroundStyle(Theme.secondaryText) }
                    } footer: { Text("Seemless checks when you open it. iOS also lets it check in the background now and then; when is up to iOS.") }
                }
            }
            .disabled(!s.onlineDiscovery)
        }
        .navigationTitle("New Releases")
        .navigationBarTitleDisplayMode(.inline)
        .task { await releases.refreshPermission() }
    }

    private func setting(_ k: WritableKeyPath<PlayerSettings, Bool>) -> Binding<Bool> {
        Binding(get: { library.settings[keyPath: k] }, set: { library.settings[keyPath: k] = $0 })
    }
}

/// The line under the followed artists: when they were last checked, and the way to the settings.
struct ReleaseMonitorStatus: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var releases: ReleaseMonitorService
    var body: some View {
        NavigationLink { ReleaseSettingsView() } label: {
            HStack(spacing: 6) {
                if releases.checking { ProgressView().controlSize(.small) } else { Image(systemName: releases.isOn ? "bell.badge" : "bell.slash") }
                Text(text).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            }
            .font(.footnote).foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 16).frame(minHeight: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("following.monitor")
    }
    private var text: String {
        if !releases.isOn { return "New releases are not checked automatically" }
        if releases.checking { return "Checking for new releases…" }
        if let p = releases.problem { return p }
        return releases.monitor.lastRun.map { "Checked \($0.formatted(.relative(presentation: .named)))" } ?? "New releases are checked automatically"
    }
}

/// The official connection to Apple Music, for those whose copy of Seemless can have one.
struct AppleMusicSettingsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var access: AppleMusicAccess
    @State private var token = ""

    var body: some View {
        ThemedForm {
            Section {
                LabeledContent("Status", value: status)
                if case .refused(let why) = access.status { Text(why).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("appleMusic.problem") }
                if access.ready { Button("Disconnect", role: .destructive) { access.disconnect() } }
                else { Button("Connect to Apple Music") { Task { await access.connectMusicKit() } }.disabled(access.status == .checking).accessibilityIdentifier("appleMusic.connect") }
            } footer: {
                Text("Releases, charts and search work without a connection, from Apple’s public catalogue. A connection adds Apple’s own similar artists and biographies, and lets Seemless add music to your Apple Music library.")
            }
            if !access.ready {
                Section {
                    SecureField("Developer token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("appleMusic.token")
                    Button("Use This Token") { let t = token; token = ""; Task { await access.useOwnToken(t) } }
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || access.status == .checking)
                } header: { Text("Your Own Token") } footer: {
                    Text("For members of Apple’s paid Developer Program. Apple does not give apps signed with a free account, as SideStore does, access by themselves. The token stays in this iPhone’s Keychain and is sent only to Apple.")
                }
            }
        }
        .navigationTitle("Apple Music")
        .navigationBarTitleDisplayMode(.inline)
    }
    private var status: String {
        switch access.status { case .ready: return "Connected"; case .checking: return "Connecting…"; case .off, .refused: return "Public Catalogue" }
    }
}
