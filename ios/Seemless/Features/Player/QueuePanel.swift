import SwiftUI
import SeemlessCore

/// The queue inside Now Playing: Shuffle, Repeat, loop playback and AutoMix as a row of pills, the
/// upcoming AutoMix (hear it, skip it), then Continue Playing: every upcoming song with its artwork and
/// artist, which can be dragged into another order, removed from its menu, or tapped to play.
struct QueuePanel: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    var secondary: Color = .white.opacity(0.6)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            pills
            List {
                if let m = player.upcomingMix, let nt = library.track(m.trackId) {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("AutoMix into “\(nt.title)”: \(m.plan.style.label)").font(.subheadline.weight(.semibold))
                            Text(m.plan.explanation).font(.caption).foregroundStyle(secondary).lineLimit(3)
                            HStack {
                                Button("Hear It") { player.previewUpcomingMix() }
                                Spacer()
                                Button("Skip This Mix") { player.skipUpcomingMix() }
                            }
                            .buttonStyle(.borderless).font(.subheadline.weight(.semibold)).padding(.top, 4)
                        }
                        .listRowBackground(Color.white.opacity(0.08))
                    }
                }
                Section {
                    // rows are identified by song and occurrence (not position), so moves and removals
                    // animate the right row; in edit mode only the drag handles show (no red delete
                    // buttons, as in the design), and a song is removed from its menu
                    ForEach(Self.rows(player.upcoming), id: \.key) { r in
                        Button { player.jumpToUpcoming(r.index) } label: { row(r.track) }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 4))
                            .contextMenu {
                                Button(role: .destructive) { player.removeUpcoming(at: IndexSet(integer: r.index)) } label: {
                                    Label("Remove from Queue", systemImage: "minus.circle")
                                }
                            }
                            .accessibilityAction(named: "Remove from Queue") { player.removeUpcoming(at: IndexSet(integer: r.index)) }
                    }
                    .onMove { player.moveUpcoming(from: $0, to: $1) }
                } header: {
                    Text("Continue Playing").font(.headline).foregroundStyle(.white).textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .overlay { if player.upcoming.isEmpty { Text("Nothing more in the queue").font(.subheadline).foregroundStyle(secondary) } }
            .accessibilityIdentifier("queue.list")
        }
    }

    struct Row { let key: String, index: Int, track: Track }

    static func rows(_ tracks: [Track]) -> [Row] {
        var seen: [UUID: Int] = [:]
        return tracks.enumerated().map { i, t in
            let n = seen[t.id, default: 0]; seen[t.id] = n + 1
            return Row(key: "\(t.id.uuidString)#\(n)", index: i, track: t)
        }
    }

    private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: t.id, size: 46, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.body).foregroundStyle(.white).lineLimit(1)
                Text(t.displayArtist).font(.subheadline).foregroundStyle(secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var pills: some View {
        HStack(spacing: 10) {
            pill("shuffle", on: player.shuffleOn, label: player.shuffleOn ? "Shuffle on" : "Shuffle off") { player.toggleShuffle() }
            pill(player.repeatMode == .one ? "repeat.1" : "repeat", on: player.repeatMode != .off,
                 label: player.repeatMode == .off ? "Repeat off" : player.repeatMode == .all ? "Repeat all" : "Repeat one") { player.cycleRepeat() }
            if library.settings.loopFeaturesEnabled {
                pill("infinity", on: library.settings.loopPlayback, label: library.settings.loopPlayback ? "Loop playback on" : "Loop playback off") {
                    player.setLoopPlayback(!library.settings.loopPlayback)
                }
            }
            pill("arrow.triangle.merge", on: library.settings.autoMix.enabled, label: library.settings.autoMix.enabled ? "AutoMix on" : "AutoMix off") {
                library.settings.autoMix.enabled.toggle(); player.applySoundSettings()
            }
        }
    }

    private func pill(_ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Capsule().fill(on ? Color.white.opacity(0.9) : Color.white.opacity(0.15)))
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
