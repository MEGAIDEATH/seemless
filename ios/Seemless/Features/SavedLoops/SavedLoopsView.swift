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
                    List {
                        ForEach(groups, id: \.trackId) { g in
                            Section(g.title) {
                                ForEach(g.loops) { l in row(l) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Saved Loops")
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

    private struct LoopGroup { let trackId: UUID; let title: String; let loops: [SavedLoop] }

    private var groups: [LoopGroup] {
        Dictionary(grouping: library.loops, by: \.trackId).map { id, loops in
            let t = library.track(id)
            let title = t.map { "\($0.title) — \($0.displayArtist)" } ?? "\(loops[0].trackTitle) (removed from library)"
            return LoopGroup(trackId: id, title: title, loops: loops.sorted { $0.createdAt < $1.createdAt })
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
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
                Text("Saved \(l.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(Theme.secondaryText)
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
