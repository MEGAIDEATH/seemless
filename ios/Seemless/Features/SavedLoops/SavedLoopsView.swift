import SwiftUI
import SeemlessCore

/// Every saved loop, grouped by song: play, rename, edit or delete.
struct SavedLoopsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var renaming: SavedLoop?
    @State private var newName = ""
    @State private var editing: SavedLoop?
    /// Shown inside another navigation stack (Library shortcut) instead of as its own tab.
    var embedded = false

    var body: some View {
        if embedded { content } else { NavigationStack { content } }
    }

    private var content: some View {
            Group {
                if library.loops.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "infinity").font(.largeTitle).foregroundStyle(Theme.accent)
                        Text("No saved loops yet").font(.headline)
                        Text("Use a detected loop or set one in the loop editor; it appears here.")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 40)
                    }
                } else {
                    ThemedList(grouped: true) {
                        ForEach(groups, id: \.trackId) { g in
                            Section {
                                ForEach(g.loops) { l in row(l) }
                            } header: { header(g) }
                        }
                    }
                }
            }
            .navigationTitle("Saved Loops")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { SortMenu(section: .savedLoops) } }
            .alert("Rename Loop", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Save") {
                    if let l = renaming { library.updateLoop(l.id) { $0.name = newName.trimmingCharacters(in: .whitespaces).isEmpty ? nil : newName } }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .sheet(item: $editing) { l in
                if let t = library.track(l.trackId) { LoopEditorView(track: t, editing: l) }
            }
    }

    private struct LoopGroup { let trackId: UUID; let title: String; let artist: String; let loops: [SavedLoop] }

    /// Loops in the chosen order, grouped by song in the order their first loop appears.
    private var groups: [LoopGroup] {
        let sorted = LibrarySorter.loops(library.loops, library.settings.sort(.savedLoops), seed: library.shuffleSeed)
        var order: [UUID] = [], byTrack: [UUID: [SavedLoop]] = [:]
        for l in sorted { if byTrack[l.trackId] == nil { order.append(l.trackId) }; byTrack[l.trackId, default: []].append(l) }
        return order.map { id in
            let loops = byTrack[id]!
            let t = library.track(id)
            return LoopGroup(trackId: id, title: t?.title ?? loops[0].trackTitle, artist: t?.displayArtist ?? "Removed from library", loops: loops)
        }
    }

    /// The song the loops below belong to, with its artwork.
    private func header(_ g: LoopGroup) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: g.trackId, size: 56, corner: 8)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "infinity").font(.system(size: 10, weight: .bold)).foregroundStyle(themeObserver.palette.onAccent)
                        .padding(4).background(Circle().fill(Theme.accent)).offset(x: 5, y: 5)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(g.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                Text(g.artist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .textCase(nil)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("loops.song.\(g.title)")
    }

    private func row(_ l: SavedLoop) -> some View {
        let track = library.track(l.trackId)
        let available = track.map { library.isAvailable($0) } ?? false
        let selected = track?.selectedLoopId == l.id
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(l.displayName).font(.body)
                    if selected { Pill(text: "CHOSEN") }
                }
                Text("\(formatTime(l.startMs)) → \(formatTime(l.endMs)) · \(String(format: "%.1f", Double(l.endMs - l.startMs) / 1000)) s · \(l.origin == .manual ? "set by hand" : "detected")")
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                Text("Saved \(l.createdAt.formatted(date: .abbreviated, time: .shortened))\(l.passCount > 0 ? " · repeated \(l.passCount)×" : "")")
                    .font(.caption2).foregroundStyle(Theme.secondaryText)
                if !available { Text("The song's file is not available.").font(.caption).foregroundStyle(.yellow) }
            }
            Spacer()
            if available {
                Button { player.playLoop(l) } label: { Image(systemName: "play.circle.fill").font(.title) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play this loop")
            }
        }
        .swipeActions {
            Button(role: .destructive) { library.deleteLoop(l.id); if player.current?.id == l.trackId { player.applyLoop() } } label: { Label("Delete", systemImage: "trash") }
            Button { newName = l.name ?? ""; renaming = l } label: { Label("Rename", systemImage: "pencil") }.tint(.blue)
            if available { Button { editing = l } label: { Label("Edit", systemImage: "slider.horizontal.3") }.tint(.orange) }
        }
        .contextMenu {
            if available, track != nil {
                Button { player.playLoop(l) } label: { Label("Play", systemImage: "play") }
                Button { library.selectLoop(selected ? nil : l.id, for: l.trackId); if player.current?.id == l.trackId { player.applyLoop() } } label: {
                    Label(selected ? "Stop Using for This Song" : "Use for This Song", systemImage: "checkmark.circle")
                }
            }
        }
    }
}
