import SwiftUI
import SeemlessCore

/// The way to the Download Manager, with the number of songs on their way.
struct DownloadsLink: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var downloads: DownloadQueueManager
    var body: some View {
        let n = downloads.queue.pendingCount
        NavigationLink { DownloadsView() } label: {
            HStack(spacing: 3) {
                Image(systemName: n > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                if n > 0 { Text("\(n)").font(.footnote.weight(.semibold).monospacedDigit()) }
            }
        }
        .accessibilityLabel(n > 0 ? "Downloads, \(n) in progress" : "Downloads")
        .accessibilityIdentifier("downloads.open")
    }
}

/// The Download Manager: what is arriving, what comes next, what is done and what did not work.
struct DownloadsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var downloads: DownloadQueueManager
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController

    var body: some View {
        let q = downloads.queue
        Group {
            if q.items.isEmpty { empty } else { list(q) }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if q.upcoming.count > 1 { EditButton() }
                if !q.items.isEmpty || !downloads.history.entries.isEmpty { menu(q) }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle").font(.system(size: 52)).foregroundStyle(Theme.accent)
            Text("No downloads").font(.title3.weight(.semibold))
            Text("Tap the download button beside a song, a release or an artist. Finished songs appear in your library by themselves.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            FreeMusicLink().padding(.top, 12)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedBackground(grouped: true)
    }

    private func menu(_ q: DownloadQueue) -> some View {
        Menu {
            if q.held || q.items.contains(where: { $0.state == .paused }) { Button { downloads.resumeAll() } label: { Label("Resume All", systemImage: "play") } }
            if !q.held && q.items.contains(where: { $0.state == .waiting || $0.state == .downloading }) { Button { downloads.pauseAll() } label: { Label("Pause All", systemImage: "pause") } }
            if !q.failed.isEmpty { Button { downloads.retryAll() } label: { Label("Try All Failed Again", systemImage: "arrow.clockwise") } }
            NavigationLink { FreeMusicView() } label: { Label("Ready to Download", systemImage: "music.note.list") }
            if !downloads.history.entries.isEmpty { NavigationLink { DownloadHistoryView() } label: { Label("History", systemImage: "clock.arrow.circlepath") }.accessibilityIdentifier("downloads.history") }
            if !q.completed.isEmpty { Button { downloads.clearCompleted() } label: { Label("Clear Completed", systemImage: "checkmark.circle") } }
            if !q.failed.isEmpty { Button(role: .destructive) { downloads.clearFailed() } label: { Label("Clear Failed", systemImage: "xmark.circle") } }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("Download actions")
        .accessibilityIdentifier("downloads.menu")
    }

    private func list(_ q: DownloadQueue) -> some View {
        let active = q.active, upcoming = q.upcoming, completed = q.completed, failed = q.failed
        return ThemedList(grouped: true) {
            if q.held {
                Section {
                    HStack {
                        Label("All downloads are paused", systemImage: "pause.circle")
                        Spacer()
                        Button("Resume") { downloads.resumeAll() }.buttonStyle(.borderless)
                    }
                }
            }
            if downloads.onlyWhileOpen && q.pendingCount > 0 {
                Section { Label("iOS does not allow this installation to download in the background. Songs arrive while Seemless is open.", systemImage: "info.circle").font(.footnote) }
            }
            if !q.albums.isEmpty { Section("Albums") { ForEach(q.albums) { AlbumProgressRow(progress: $0) } } }
            if !active.isEmpty { Section("Downloading · \(active.count)") { ForEach(active) { ActiveDownloadRow(item: $0, meter: downloads.meter) } } }
            if !upcoming.isEmpty {
                Section("Queued · \(upcoming.count)") {
                    ForEach(upcoming) { QueuedDownloadRow(item: $0) }
                        .onMove { downloads.moveUpcoming(from: $0, to: $1) }
                }
            }
            if !completed.isEmpty {
                Section {
                    ForEach(completed) { i in completedRow(i) }
                } header: { Text("Completed · \(completed.count)") } footer: { Text("Removing a download from this list does not delete the song from your library.") }
            }
            if !failed.isEmpty { Section("Failed · \(failed.count)") { ForEach(failed) { FailedDownloadRow(item: $0) } } }
        }
    }

    private func completedRow(_ i: DownloadItem) -> some View {
        let track = library.track(i.id)
        return HStack(spacing: 12) {
            if track != nil { ArtworkImage(trackId: i.id, size: 48, corner: 6) } else { RemoteArtwork(url: i.item.artwork(pixels: 200), size: 48, corner: 6) }
            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? i.item.name).lineLimit(1)
                Text([track?.artist ?? i.item.artist, track?.album ?? i.item.album].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                Text([quality(i, track), i.fileSize.map(Bytes.text), "from " + i.candidate.sourceName, track == nil ? "removed from your library" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
            }
            Spacer(minLength: 4)
            if let track {
                Button { player.play([track], startAt: 0, shuffle: false) } label: { Image(systemName: "play.circle.fill").font(.title2).frame(width: 44, height: 44) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Play \(track.title)")
                    .accessibilityIdentifier("downloads.play.\(track.title)")
            }
        }
        .swipeActions { Button("Remove from List") { downloads.remove(i.id) }.tint(.gray) }
        .contextMenu { Button { downloads.remove(i.id) } label: { Label("Remove from List", systemImage: "minus.circle") } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.completed.\(i.item.name)")
    }
}

extension DownloadsView {
    /// "AAC 256 kbps", measured in the file, and what it was made from.
    private func quality(_ i: DownloadItem, _ t: Track?) -> String? {
        guard let o = t?.download, let b = o.bitrate else { return i.format }
        return "\(i.format ?? "AAC") \(Int((Double(b) / 1000).rounded())) kbps" + (o.convertedFrom.map { ", converted from \($0)" } ?? "")
    }
}

/// How many songs of an album have arrived.
private struct AlbumProgressRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let progress: DownloadQueue.AlbumProgress
    var body: some View {
        HStack(spacing: 12) {
            RemoteArtwork(url: progress.album.artwork(pixels: 200), size: 44, corner: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(progress.album.album ?? "Album").lineLimit(1)
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                Text("\(progress.completed) of \(progress.total) songs" + (progress.failed > 0 ? " · \(progress.failed) failed" : "")).font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

enum Bytes { static func text(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) } }

/// Picture, title, artist and album of a download, with room for its state below and buttons at the end.
private struct DownloadRowFrame<Status: View, Buttons: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let item: DownloadItem
    @ViewBuilder let status: Status
    @ViewBuilder let buttons: Buttons
    var body: some View {
        HStack(spacing: 12) {
            RemoteArtwork(url: item.item.artwork(pixels: 200), size: 52, corner: 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.item.name).lineLimit(1)
                Text([item.item.artist, item.item.album].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                status
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) { buttons }.buttonStyle(.borderless)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct DownloadIcon: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 38, height: 44).contentShape(Rectangle()) }
            .accessibilityLabel(label)
    }
}

private struct ActiveDownloadRow: View {
    @EnvironmentObject var downloads: DownloadQueueManager
    let item: DownloadItem
    @ObservedObject var meter: DownloadMeter

    var body: some View {
        let r = meter.readings[item.id]
        let received = r?.received ?? item.received, total = r?.total ?? item.total
        let fraction = item.state == .importing ? 1 : (r?.fraction ?? item.fraction)
        DownloadRowFrame(item: item) {
            HStack(spacing: 8) {
                ProgressView(value: fraction ?? 0)
                if let fraction, item.state != .importing { Text("\(Int(fraction * 100)) %").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText).fixedSize() }
            }
            Text(text(r, received, total)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                .lineLimit(item.state == .importing ? 2 : 1).minimumScaleFactor(0.8)
        } buttons: {
            if item.state == .downloading { DownloadIcon(symbol: "pause.fill", label: "Pause \(item.item.name)") { downloads.pause(item.id) } }
            if item.state == .paused { DownloadIcon(symbol: "play.fill", label: "Resume \(item.item.name)") { downloads.resume(item.id) } }
            if item.state != .importing { DownloadIcon(symbol: "xmark", label: "Cancel \(item.item.name)") { downloads.remove(item.id) } }
        }
        .accessibilityIdentifier("downloads.active.\(item.item.name)")
    }

    private func text(_ r: DownloadMeter.Reading?, _ received: Int64, _ total: Int64?) -> String {
        if item.state == .importing { return "Checking, saving as AAC and adding to your library…" }
        if item.state == .downloading {
            if r?.waitingForConnection == true { return "Waiting for a connection" }
            if received == 0 { return "Starting…" }
        }
        let size = total.map { "\(Bytes.text(received)) of \(Bytes.text($0))" } ?? Bytes.text(received)
        if item.state == .paused { return size + " · Paused" }
        return size + (r.flatMap { $0.speed > 0 ? " · " + Bytes.text(Int64($0.speed)) + "/s" : nil } ?? "")
    }
}

private struct QueuedDownloadRow: View {
    @EnvironmentObject var downloads: DownloadQueueManager
    let item: DownloadItem
    var body: some View {
        DownloadRowFrame(item: item) {
            Text(text).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
        } buttons: {
            if item.state == .paused { DownloadIcon(symbol: "play.fill", label: "Resume \(item.item.name)") { downloads.resume(item.id) } }
            else { DownloadIcon(symbol: "pause.fill", label: "Pause \(item.item.name)") { downloads.pause(item.id) } }
            DownloadIcon(symbol: "xmark", label: "Cancel \(item.item.name)") { downloads.remove(item.id) }
        }
        .accessibilityIdentifier("downloads.queued.\(item.item.name)")
    }
    private var text: String {
        if item.state == .paused { return item.resumable == false ? "Paused. This source cannot continue a download, so it will start from the beginning." : "Paused" }
        if let f = item.failure { return f.message + " Trying again soon." }
        return "Waiting"
    }
}

private struct FailedDownloadRow: View {
    @EnvironmentObject var downloads: DownloadQueueManager
    let item: DownloadItem
    var body: some View {
        DownloadRowFrame(item: item) {
            Text(item.failure?.message ?? "The download did not work.").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            DownloadIcon(symbol: "arrow.clockwise", label: "Try \(item.item.name) again") { downloads.retry(item.id) }
            DownloadIcon(symbol: "xmark", label: "Remove \(item.item.name)") { downloads.remove(item.id) }
        }
        .accessibilityIdentifier("downloads.failed.\(item.item.name)")
    }
}
