import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// Account › Sync: the same library on the user's iPhones, through a folder in iCloud Drive.
struct SyncView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var sync: SyncService
    @State private var choosing = false

    var body: some View {
        ThemedForm {
            if sync.memory.bookmark == nil { start } else { state; details }
            ArtworkFinderSection(finder: sync.artwork)
            Section("What Is Synchronized") {
                point("music.note.list", "Playlists with their pictures and order, favourites, followed artists, smart playlists and Rotation preferences")
                point("chart.bar", "Listens, play counts, Replays and milestones. Statistics are worked out from the listens of all your iPhones.")
                point("pencil", "Edited song information and artist information, saved loops, settings, your name and picture")
                point("photo", "Not the pictures of songs: they took most of the time and space. Each iPhone gets them from the internet, one lookup per album.")
                point("iphone", "Not music files: a song whose music is only on the other iPhone is listed as “Not on this iPhone”. Share it with its music to play it here.")
            }
            if !sync.memory.ledger.conflicts.isEmpty { conflicts }
        }
        .navigationTitle("Sync")
        .navigationBarTitleDisplayMode(.inline)
        .settingsHelp([SettingsHelp.sync])
        .onAppear { sync.countPending() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { r in if case .success(let u) = r { sync.choose(u) } }
        .alert("This Folder Is Shared", isPresented: Binding(get: { sync.sharedFolder != nil }, set: { if !$0 { sync.sharedFolder = nil } })) {
            Button("Use It Anyway") { if let u = sync.sharedFolder { sync.sharedFolder = nil; sync.choose(u, evenIfShared: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Everyone who can open this folder could read your playlists and listening statistics.") }
    }

    private var start: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.icloud").font(.system(size: 40)).foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text("The same Seemless on your iPhones").font(.title3.weight(.bold))
                Text("Choose a folder in iCloud Drive, and the same folder on your other iPhone. Seemless then keeps both libraries the same by itself while it is open.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, 6)
            Button { choosing = true } label: { Label("Choose Folder…", systemImage: "folder") }.accessibilityIdentifier("sync.choose")
        } footer: { Text("Both libraries are merged; nothing in them is replaced or deleted. Your iPhones must use the same Apple Account. For different accounts use Export My Seemless Profile.") }
    }

    private var state: some View {
        Section {
            Toggle("Sync", isOn: Binding(get: { sync.isOn }, set: { $0 ? sync.turnOn() : sync.turnOff() })).accessibilityIdentifier("sync.enabled")
            HStack(spacing: 10) {
                switch sync.status {
                case .off: icon("pause.circle", Theme.secondaryText); Text("Off")
                case .idle: icon("checkmark.circle.fill", Theme.accent); Text(sync.memory.lastSuccess == nil ? "Waiting" : "Up to date with the folder")
                case .working(let s): ProgressView(); Text(s)
                case .failed(let s): icon("exclamationmark.triangle.fill", .orange); Text(s)
                case .question: icon("questionmark.circle.fill", .orange); Text("Waiting for your answer")
                }
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("sync.status")
            if case .question(let n) = sync.status {
                Text("\(n) songs, playlists or other things that were synchronized before are gone from this iPhone. Were they deleted on purpose?").font(.subheadline)
                Button("Bring Them Back") { sync.answer(removeEverywhere: false) }
                Button("Remove Them on My Other iPhones Too", role: .destructive) { sync.answer(removeEverywhere: true) }
            }
            if sync.isOn {
                if case .failed = sync.status { Button("Try Again") { sync.sync() }.accessibilityIdentifier("sync.retry") }
                else { Button("Sync Now") { sync.sync() }.disabled(sync.isWorking).accessibilityIdentifier("sync.now") }
            }
        } footer: { Text("Seemless syncs while it is open. iCloud Drive decides when files travel, so changes can take a while to reach the other iPhone.") }
    }
    private func icon(_ n: String, _ c: Color) -> some View { Image(systemName: n).foregroundStyle(c).accessibilityHidden(true) }

    private var details: some View {
        Section("Details") {
            LabeledContent("Last successful sync", value: sync.memory.lastSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
            if sync.isOn { LabeledContent("Changes not sent yet", value: sync.pending.map { $0 == 0 ? "None" : "\($0)" } ?? "…").accessibilityIdentifier("sync.pending") }
            LabeledContent("Other iPhones", value: sync.memory.otherDevices.isEmpty ? "None yet" : sync.memory.otherDevices.joined(separator: ", "))
            if let f = sync.folder {
                LabeledContent("iCloud Drive", value: !f.inICloud ? "Folder is not in iCloud" : f.waitingForUpload > 0 ? "\(f.waitingForUpload) files waiting to upload" : "Uploaded")
                if !f.inICloud { Label("Only this iPhone can see this folder. Choose one in iCloud Drive to reach your other iPhone.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
            } else if sync.isOn, !sync.isWorking { LabeledContent("iCloud Drive", value: "Folder not available") }
            ForEach(sync.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
            LabeledContent("Folder", value: sync.memory.folderName ?? "")
            if sync.memory.songList != nil { LabeledContent("Song list", value: SyncSongList.fileName(UIDevice.current.name)) }
            Button("Choose Another Folder…") { choosing = true }.disabled(sync.isWorking)
        }
    }

    private var conflicts: some View {
        Section {
            ForEach(sync.memory.ledger.conflicts.suffix(20).reversed()) { c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.what).font(.subheadline.weight(.semibold))
                    Text(c.result).font(.footnote)
                    Text(c.at.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            Button("Clear List") { sync.forgetConflicts() }
        } header: { Text("Changed on Both iPhones") }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).font(.subheadline) } icon: { Image(systemName: symbol).foregroundStyle(Theme.accent) }
    }
}
