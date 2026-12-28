import SwiftUI
import SeemlessCore

/// The button beside a song that is not in the library. It says before the tap what is possible: a filled arrow
/// when a source offers the song, a cloud with a line through it when none does (it then leads to Apple Music),
/// a plain arrow until that is known.
struct GetSongButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var availability: DownloadAvailability
    let item: CatalogueItem
    @State private var sheet: DownloadRequest?

    var body: some View {
        Group {
            if availability[item] == .unavailable {
                Menu { NotOfferedMenu(item: item) { sheet = DownloadRequest(item) } } label: {
                    Image(systemName: "icloud.slash").font(.body).foregroundStyle(Theme.secondaryText).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("\(item.name) is not offered as a download")
            } else {
                Button { sheet = DownloadRequest(item) } label: {
                    Image(systemName: availability[item] == .available ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .font(.title3.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Download \(item.name)")
                .accessibilityHint(availability[item] == .available ? "Ready to download" : "")
            }
        }
        .accessibilityIdentifier("download.\(item.name)")
        .sheet(item: $sheet) { DownloadSheet(request: $0) }
        .onAppear { if library.settings.onlineDiscovery { availability.check([item]) } }
    }
}

/// What can be done with a song that nobody offers as a download.
struct NotOfferedMenu: View {
    @EnvironmentObject var access: AppleMusicAccess
    @Environment(\.openURL) private var openURL
    let item: CatalogueItem
    let details: () -> Void
    var body: some View {
        if let u = item.appleMusicURL { Button { openURL(u) } label: { Label("Play in Apple Music", systemImage: "arrow.up.forward.app") } }
        if access.ready { AddToAppleMusicButton(item: item) }
        Button(action: details) { Label("Not Offered as a Download…", systemImage: "info.circle") }
    }
}

extension CatalogueItem {
    var appleMusicURL: URL? { (trackURL ?? albumURL).flatMap(URL.init(string:)) }
}

/// Adds a song or release to the user's own Apple Music library. Only shown while Seemless is connected to it.
struct AddToAppleMusicButton: View {
    @EnvironmentObject var access: AppleMusicAccess
    @EnvironmentObject var library: LibraryModel
    let item: CatalogueItem
    var body: some View {
        let done = access.added.contains(item.id)
        Button {
            let access = access, library = library, item = item
            Task { @MainActor in if let why = await access.add(item) { library.notice = why } }
        } label: { Label(done ? "In Your Apple Music Library" : "Add to Apple Music Library", systemImage: done ? "checkmark" : "plus.rectangle.on.rectangle") }
        .disabled(done)
    }
}
