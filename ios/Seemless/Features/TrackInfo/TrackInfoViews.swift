import SwiftUI
import SeemlessCore

/// Edits a song's tags. FLAC and MP3 files are rewritten (safely, via a complete copy); for other
/// formats the edit is saved in Seemless's library and the file is left as it is. The original
/// values are kept so the edit can be reverted.
struct TagEditorView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    let trackId: UUID
    @State private var tags: TagSnapshot?
    @State private var year = ""
    @State private var trackNo = ""
    @State private var discNo = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                if let t = library.track(trackId), tags != nil {
                    Section {
                        TextField("Title", text: Binding(get: { tags!.title }, set: { tags!.title = $0 }))
                        optional("Artist", \.artist)
                        optional("Album", \.album)
                        optional("Album Artist", \.albumArtist)
                        optional("Genre", \.genre)
                        TextField("Year", text: $year).keyboardType(.numberPad)
                        TextField("Track Number", text: $trackNo).keyboardType(.numberPad)
                        TextField("Disc Number", text: $discNo).keyboardType(.numberPad)
                    }
                    Section {
                        Text(TagWriter.canWrite(library.fileURL(t))
                             ? "Changes are written into Seemless's copy of the \(t.format) file. The audio is not touched."
                             : "\(t.format) files are not rewritten on iOS: the changes are kept in Seemless's library (and used everywhere in the app).")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                        if t.originalTags != nil {
                            Button("Revert to Original Tags", role: .destructive) {
                                do { _ = try library.revertTags(trackId); load(); message = "Reverted." } catch { message = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit Tags")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(tags?.title.trimmingCharacters(in: .whitespaces).isEmpty ?? true) }
            }
            .onAppear(perform: load)
            .alert("Tags", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }

    private func optional(_ label: String, _ kp: WritableKeyPath<TagSnapshot, String?>) -> some View {
        TextField(label, text: Binding(get: { tags?[keyPath: kp] ?? "" }, set: { tags?[keyPath: kp] = $0.isEmpty ? nil : $0 }))
    }

    private func load() {
        guard let t = library.track(trackId) else { return }
        tags = t.tagSnapshot
        year = t.year.map(String.init) ?? ""; trackNo = t.trackNumber.map(String.init) ?? ""; discNo = t.discNumber.map(String.init) ?? ""
    }

    private func save() {
        guard var new = tags else { return }
        new.year = Int(year); new.trackNumber = Int(trackNo); new.discNumber = Int(discNo)
        do {
            switch try library.editTags(trackId, to: new) {
            case .writtenToFile: dismiss()
            case .savedInLibraryOnly(let reason): message = reason
            }
            player.applyLoop()
        } catch { message = "The tags could not be saved: \(error.localizedDescription). Nothing was changed." }
    }
}

/// Technical and listening details of a song.
struct TrackInfoView: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let trackId: UUID

    var body: some View {
        NavigationStack {
            List {
                if let t = library.track(trackId) {
                    Section {
                        HStack(spacing: 14) {
                            ArtworkView(image: library.artwork(for: t), size: 80, corner: 10)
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
                        row("Tags", t.tagsWrittenToFile ? "Edited in the file" : (t.originalTags != nil ? "Edited in the library" : "From the file"))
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
                        row("Unloopable", t.unloopable ? "Yes (always plays to the end)" : "No")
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
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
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
