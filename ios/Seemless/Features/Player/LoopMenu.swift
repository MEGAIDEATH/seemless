import SwiftUI
import SeemlessCore

/// The sheets Now Playing can open.
enum NowPlayingSheet: String, Identifiable {
    case candidates, loopEditor, savedLoops, fetcher
    var id: String { rawValue }
}

/// The playing song's loop: its state, which loop repeats, the automatic settings and the loop tools.
/// A button of its own beside the heart, filled while the song is looping.
struct LoopMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let track: Track
    let open: (NowPlayingSheet) -> Void

    var body: some View {
        let t = library.track(track.id) ?? track
        let saved = library.loops(for: t.id)
        Menu {
            Section(status(t)) {
                Toggle(isOn: Binding(get: { library.settings.loopPlayback }, set: { player.setLoopPlayback($0) })) {
                    Label("Loop Playback", systemImage: "infinity")
                }
                Toggle(isOn: Binding(get: { library.settings.useDetectedLoopByDefault },
                                     set: { library.settings.useDetectedLoopByDefault = $0; player.applyLoop() })) {
                    Label("Use Detected Loops Automatically", systemImage: "wand.and.stars")
                }
            }
            if !saved.isEmpty {
                Picker("Loop to Play", selection: Binding(get: { t.selectedLoopId }, set: { library.selectLoop($0, for: t.id); player.applyLoop() })) {
                    Text(library.settings.useDetectedLoopByDefault ? "Best Detected Loop" : "None").tag(UUID?.none)
                    ForEach(saved) { Text($0.displayName).tag(UUID?.some($0.id)) }
                }
                .pickerStyle(.inline)
            }
            Section {
                Button { open(.candidates) } label: { Label("Loop Candidates…", systemImage: "wand.and.stars") }
                Button { open(.loopEditor) } label: { Label("Edit Loop…", systemImage: "slider.horizontal.below.square.filled.and.square") }
                Button { open(.savedLoops) } label: { Label("Saved Loops…", systemImage: "list.bullet") }
            }
        } label: {
            PlayerCircle(symbol: "infinity", on: player.isLooping)
        }
        .accessibilityLabel("Loop").accessibilityValue(player.isLooping ? "On" : "Off")
        .accessibilityIdentifier("nowPlaying.loop")
    }

    /// One line: what repeats now, or why nothing does.
    private func status(_ t: Track) -> String {
        if t.unloopable { return "This song always plays to its end" }
        if let r = player.resolved {
            let what: String
            switch r.source {
            case .saved(let id): what = library.loops.first { $0.id == id }?.displayName ?? "Saved loop"
            case .detected: what = "Best detected loop"
            }
            return "\(what): \(formatTime(r.startMs)) – \(formatTime(r.endMs))"
        }
        // asked, not observed: the search reports its progress several times a second, and each report would
        // build an open menu anew
        switch player.loopSearch(t.id) {
        case .queued?, .running?: return "Finding loop points…"
        case .failed(let m)?: return "Analysis failed: \(m)"
        case nil: return library.loopAvailability(t).label
        }
    }
}
