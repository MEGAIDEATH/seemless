import SwiftUI
import SeemlessCore

/// Edits a song's tags. FLAC and MP3 files are rewritten (safely, via a complete copy); for other
/// formats the edit is saved in Seemless's library and the file is left as it is. The original
/// values are kept so the edit can be reverted.
/// Technical and listening details of a song.
struct TrackInfoView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let trackId: UUID

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                if let t = library.track(trackId) {
                    Section {
                        HStack(spacing: 14) {
                            ArtworkImage(trackId: t.id, size: 80, corner: 10)
                            VStack(alignment: .leading) {
                                Text(t.title).font(.headline)
                                Text(t.displayArtist).foregroundStyle(Theme.secondaryText)
                                Text(t.displayAlbum).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                    Section("File") {
                        row("Format", t.format)
                        row("Sample rate", "\(t.sampleRate) Hz")
                        row("Channels", "\(t.channels)")
                        if let b = t.bitDepth { row("Bit depth", "\(b)-bit") }
                        row("Duration", formatTime(t.durationMs))
                        row("Size", ByteCountFormatter.string(fromByteCount: t.fileSize, countStyle: .file))
                        row("Tags", !t.libraryOnlyFields.isEmpty ? "Edited in Seemless's library only" : (t.tagsWrittenToFile ? "Edited in the file" : "From the file"))
                    }
                    Section("Catalogue") {
                        if let c = t.catalogue {
                            if let d = c.releaseDay { row("Released", CatalogueItemView.day(d)) }
                            if let e = c.explicit { row("Explicit", e ? "Yes" : "No") }
                            if let r = c.copyright { row("Copyright", r) }
                            if let u = (c.trackURL ?? c.albumURL).flatMap(URL.init(string:)) { Link("Open in Apple Music", destination: u) }
                        }
                        ForEach(TagField.allCases.filter { t.provenance[$0.rawValue] != nil }, id: \.self) { f in
                            row("\(RecognitionResultView.fieldName(f)) from", t.provenance[f.rawValue] ?? "")
                        }
                        NavigationLink("Fetch Metadata") { MetadataFetcherView(target: .track(t.id)) }.accessibilityIdentifier("songInfo.fetch")
                    }
                    Section("Listening") {
                        row("Plays", "\(t.playCount)")
                        row("Skips", "\(t.skipCount)")
                        row("Rating", t.rating == 0 ? "None" : String(repeating: "★", count: t.rating))
                        row("Added", t.addedAt.formatted(date: .abbreviated, time: .shortened))
                        if let l = t.lastPlayedAt { row("Last played", l.formatted(date: .abbreviated, time: .shortened)) }
                    }
                    Section("Sound") {
                        if let l = t.loudness {
                            row("Loudness", String(format: "%.1f LUFS", l.integratedLufs))
                            row("True peak", String(format: "%.1f dBTP", l.truePeakDb))
                            let d = LoudnessNormalization.decide(l, targetLufs: library.settings.normalizationTargetLufs, manualDb: t.manualGainDb)
                            row("Playback gain", String(format: "%+.1f dB%@", d.appliedDb, d.peakLimited ? " (limited by the peak)" : ""))
                        } else { row("Loudness", "Measured when the song plays") }
                        if let m = t.mixAnalysis {
                            row("Tempo", m.bpm > 0 ? String(format: "%.1f BPM", m.bpm) : "No steady beat")
                            row("Key", keyName(m))
                        }
                    }
                    Section("Loop") {
                        row("Saved loops", "\(library.loops(for: t.id).count)")
                        LoopAvailabilityBadge(status: library.loopAvailability(t))
                    }
                }
            }
            .navigationTitle("Song Info")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func row(_ k: String, _ v: String) -> some View { HStack { Text(k); Spacer(); Text(v).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.trailing) } }

    private func keyName(_ m: MixAnalysis) -> String {
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        return m.keyConfidence < 0.1 ? "Unclear" : "\(names[m.keyRoot]) \(m.keyMinor ? "minor" : "major")"
    }
}

/// What plays next: reorder, remove, jump.
struct QueueView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                if let t = player.current {
                    Section("Now Playing") { TrackRow(track: t) }
                }
                if let m = player.upcomingMix, let nt = library.track(m.trackId) {
                    Section("AutoMix") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Into “\(nt.title)”: \(m.plan.style.label)").font(.subheadline.weight(.semibold))
                            Text(m.plan.explanation).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        HStack {
                            Button("Hear It") { player.previewUpcomingMix() }
                            Spacer()
                            Button("Skip This Mix") { player.skipUpcomingMix() }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Section("Up Next") {
                    ForEach(Array(player.upcoming.enumerated()), id: \.offset) { i, t in
                        Button { player.jumpToUpcoming(i) } label: { TrackRow(track: t) }.buttonStyle(.plain)
                    }
                    .onDelete { player.removeUpcoming(at: $0) }
                    .onMove { player.moveUpcoming(from: $0, to: $1) }
                }
            }
            .navigationTitle("Queue")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .overlay { if player.upcoming.isEmpty && player.current == nil { Text("Nothing is playing").foregroundStyle(Theme.secondaryText) } }
        }
    }
}
