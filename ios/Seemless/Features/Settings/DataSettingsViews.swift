import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// Settings › Backup & Restore.
struct BackupView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @ObservedObject var service: BackupService
    @State private var includeAudio = false
    @State private var estimate: LibraryBackup.Estimate?
    @State private var picking = false
    @State private var inspection: BackupService.Inspection?
    @State private var shareURL: URL?

    var body: some View {
        ThemedForm {
            Section {
                Toggle("Include audio files", isOn: $includeAudio)
                if let e = estimate {
                    LabeledContent("Backup size", value: ByteCountFormatter.string(fromByteCount: Int64(e.withoutAudio + (includeAudio ? e.audio : 0)), countStyle: .file))
                    if includeAudio { Text("Includes \(e.audioFiles) audio files. Make sure there is enough free space on this iPhone.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                }
                Button { service.backUp(includeAudio: includeAudio) } label: { Label("Back Up Now", systemImage: "externaldrive.badge.plus") }
                    .disabled(service.isWorking)
                if let u = service.lastBackup {
                    Button { shareURL = u } label: { Label("Share Last Backup…", systemImage: "square.and.arrow.up") }
                }
            } header: { Text("Back Up") }
            Section {
                Button { picking = true } label: { Label("Restore from a Backup…", systemImage: "arrow.counterclockwise") }
                    .disabled(service.isWorking)
            } header: { Text("Restore") }
            status
        }
        .navigationTitle("Backup & Restore")
        .settingsHelp([SettingsHelp.backup])
        .onAppear { if estimate == nil { let s = service; DispatchQueue.global(qos: .utility).async { let e = s.estimate(); DispatchQueue.main.async { estimate = e } } } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, ProfileExportView.protectedType]) { r in
            guard case .success(let url) = r else { return }
            service.inspect(url) { if case .success(let i) = $0 { inspection = i } }
        }
        .sheet(item: $inspection) { i in RestoreView(service: service, inspection: i) }
        .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { if $0 == nil { shareURL = nil } })) { ShareSheet(items: [$0.url]) }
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

/// What a backup holds, and how to restore it.
struct RestoreView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var service: BackupService
    let inspection: BackupService.Inspection
    @State private var mode: LibraryBackup.Mode = .merge
    @State private var restoreSettings = false
    @State private var confirmReplace = false

    var body: some View {
        let m = inspection.summary.manifest
        let plan = service.plan(inspection, mode: mode, restoreSettings: restoreSettings)
        NavigationStack {
            ThemedForm {
                Section("Backup") {
                    LabeledContent("Made", value: m.createdAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("By", value: "Seemless \(m.appVersion) (\(m.platform))")
                    LabeledContent("Songs", value: "\(m.media.tracks)")
                    LabeledContent("Audio files", value: m.media.audioIncluded ? "\(m.media.audioFiles)" : "Not included")
                    LabeledContent("Saved loops", value: "\(m.media.loops)")
                    LabeledContent("Playlists", value: "\(m.media.playlists)")
                    LabeledContent("Listens", value: "\(m.media.historyRecords)")
                    Label("Checked: every file matches its checksum.", systemImage: "checkmark.seal").font(.footnote)
                }
                Section {
                    Picker("Restore", selection: $mode) {
                        Text("Merge into this library").tag(LibraryBackup.Mode.merge)
                        Text("Replace this library").tag(LibraryBackup.Mode.replace)
                    }
                    .pickerStyle(.inline).labelsHidden()
                    Toggle("Also restore settings and appearance", isOn: $restoreSettings)
                } footer: {
                    // a warning, so it stays here; what merging does is in the info view
                    if mode == .replace {
                        Text("This library becomes exactly the backup's. \(plan.removedTrackIds.count) song\(plan.removedTrackIds.count == 1 ? "" : "s") here that the backup does not have will be removed from Seemless, with Seemless's copies of their files.")
                    }
                }
                Section {
                    // more of what is inside, for an exported profile
                    if let n = inspection.summary.snapshot.settings.profileName, !n.isEmpty { LabeledContent("Profile", value: n) }
                    if inspection.summary.hasPhoto { LabeledContent("Profile picture", value: plan.photo ? "Will be used" : "Yours is kept") }
                    LabeledContent("Milestones", value: "\(inspection.summary.snapshot.milestones.count)")
                    LabeledContent("Followed artists", value: "\(inspection.summary.snapshot.followedArtists.count)")
                }
                Section("Result") {
                    LabeledContent("Songs after restoring", value: "\(plan.snapshot.tracks.count)")
                    LabeledContent("Added", value: "\(plan.added)")
                    if plan.duplicatesSkipped > 0 { LabeledContent("Duplicates merged", value: "\(plan.duplicatesSkipped)") }
                    if plan.withoutAudio > 0 {
                        Text("\(plan.withoutAudio) song\(plan.withoutAudio == 1 ? "" : "s") will have no audio (not in the backup); they stay listed as missing, with their loops and history, until you import the files.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
                if case .working(let s, let f) = service.phase {
                    Section {
                        if let f { ProgressView(s, value: f) } else { ProgressView(s) }
                        Button("Stop", role: .destructive) { service.cancel() }
                    }
                }
            }
            .navigationTitle("Restore Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(service.isWorking) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore") { if mode == .replace { confirmReplace = true } else { run(plan) } }.disabled(service.isWorking)
                }
            }
            .confirmationDialog("Replace this library?", isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Replace Library", role: .destructive) { run(plan) }
            } message: { Text("\(plan.removedTrackIds.count) songs that are not in the backup will be removed from Seemless. Songs in your music folders are never deleted.") }
        }
        .interactiveDismissDisabled(service.isWorking)
    }

    private func run(_ plan: LibraryBackup.Plan) {
        if let c = player.current, !plan.snapshot.tracks.contains(where: { $0.id == c.id }) { player.stop() }
        service.restore(inspection, plan: plan) { _ in dismiss() }
    }
}

/// Settings › Music Folders.
struct MusicFoldersView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @ObservedObject var service: MusicFolderService
    @State private var picking = false
    @State private var copyFiles = false
    @State private var pendingRemove: MusicFolder?

    var body: some View {
        ThemedForm {
            Section {
                ForEach(service.folders) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(f.name, systemImage: "folder").font(.headline)
                            Spacer()
                            if case .scanning = service.status[f.id] {
                                Button("Stop") { service.cancel(f.id) }.font(.subheadline).buttonStyle(.borderless)
                            } else {
                                Button { service.rescan(f.id) } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless)
                                    .accessibilityLabel("Rescan \(f.name)")
                            }
                        }
                        Text(statusLine(f)).font(.footnote).foregroundStyle(Theme.secondaryText)
                        if case .scanning(let d, let t) = service.status[f.id], t > 0 { ProgressView(value: Double(d), total: Double(t)) }
                    }
                    .swipeActions { Button(role: .destructive) { pendingRemove = f } label: { Label("Remove", systemImage: "trash") } }
                }
                if service.folders.isEmpty { Text("No music folders yet.").foregroundStyle(Theme.secondaryText) }
            } header: { Text("Folders") }
            Section {
                Toggle("Copy songs into Seemless", isOn: $copyFiles)
                Button { picking = true } label: { Label("Add Music Folder…", systemImage: "folder.badge.plus") }
                if !service.folders.isEmpty { Button { service.rescanAll() } label: { Label("Rescan All", systemImage: "arrow.clockwise") } }
            }
            if let m = service.lastMessage { Section { Text(m).font(.footnote) } }
        }
        .navigationTitle("Music Folders")
        .settingsHelp([SettingsHelp.folders])
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { r in
            if case .success(let url) = r { service.add(url, copyFiles: copyFiles) }
        }
        .confirmationDialog("Remove “\(pendingRemove?.name ?? "")”?", isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }), titleVisibility: .visible) {
            Button("Remove Folder", role: .destructive) { if let f = pendingRemove { service.remove(f.id) }; pendingRemove = nil }
        } message: { Text("Its songs are removed from Seemless (saved loops are kept). The folder and its files are not touched.") }
    }

    private func statusLine(_ f: MusicFolder) -> String {
        var parts = [f.copyFiles ? "Copied in" : "Played in place", "\(library.tracks.filter { $0.folderId == f.id }.count) songs"]
        if let d = f.lastScanAt { parts.append("scanned \(d.formatted(.relative(presentation: .named)))") }
        parts.append((service.status[f.id] ?? .ready).label)
        return parts.joined(separator: " · ")
    }
}

/// Settings › Export to Files.
struct FilesExportView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @State private var message: String?

    var body: some View {
        ThemedForm {
            Section {
                ForEach(FilesExporter.Kind.allCases) { k in
                    Button { run(k) } label: { Label(k.title, systemImage: "square.and.arrow.down.on.square") }
                }
            }
            if let message { Section { Text(message).font(.footnote) } }
        }
        .navigationTitle("Export to Files")
        .settingsHelp([SettingsHelp.filesExport])
        .onAppear { FilesLocations.ensureFolders() }
    }

    private func run(_ k: FilesExporter.Kind) {
        do {
            let n = try FilesExporter.export(k, library: library)
            message = n == 0 ? "Nothing to export for \(k.title)." : "Saved \(n) file\(n == 1 ? "" : "s") in Files › Seemless › \(k.folder)."
        } catch { message = "The export failed: \(error.localizedDescription)" }
    }
}

/// Presents the restore screen when a backup is opened from Files or another app.
struct RestoreHost: View {
    @ObservedObject var service: BackupService
    @State private var password = ""
    var body: some View {
        Color.clear
            .alert(service.wrongPassword ? "Wrong Password" : "Protected Profile", isPresented: Binding(get: { service.lockedFile != nil }, set: { if !$0 { password = "" } })) {
                SecureField("Password", text: $password).accessibilityIdentifier("restore.password")
                Button("Open") { let p = password; password = ""; service.unlock(p) }
                Button("Cancel", role: .cancel) { service.cancelUnlock() }
            } message: { Text(service.wrongPassword ? "The password is not right, or the file is damaged. Try again." : "Enter the password this profile was exported with.") }
            .sheet(item: Binding(get: { service.pendingInspection }, set: { service.pendingInspection = $0 })) { i in RestoreView(service: service, inspection: i) }
    }
}
