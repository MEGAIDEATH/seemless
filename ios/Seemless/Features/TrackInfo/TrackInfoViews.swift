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
                    Section("Song") {
                        row("Track", t.trackNumber.map { n in t.trackTotal.map { "\(n) of \($0)" } ?? "\(n)" } ?? "Not in the file", from: t.provenance["track"])
                        if let d = t.discNumber { row("Disc", t.discTotal.map { "\(d) of \($0)" } ?? "\(d)", from: t.provenance["disc"]) }
                        row(t.allGenres.count > 1 ? "Genres" : "Genre", t.allGenres.isEmpty ? "Not in the file" : t.allGenres.joined(separator: ", "), from: t.provenance["genre"])
                        row("Original release", SongDates.display(t.dates.original) ?? "Not in the file", from: t.provenance["originalDate"])
                        if let d = SongDates.display(t.dates.release) ?? t.year.map(String.init) { row(t.dates.isLaterEdition ? "This edition" : "Release", d, from: t.provenance["releaseDate"] ?? t.provenance["year"]) }
                        if let d = SongDates.display(t.dates.reissue) { row("Reissue", d) }
                        if let d = SongDates.display(t.dates.recorded) { row("Recorded", d) }
                        if let c = t.composer { row("Composer", c, from: t.provenance["composer"]) }
                    }
                    Section("File") {
                        row("Format", t.format)
                        if let b = t.download?.bitrate ?? t.bitrate { row("Bitrate", "\(Int((Double(b) / 1000).rounded())) kbps") }
                        row("Sample rate", "\(t.sampleRate) Hz")
                        row("Channels", "\(t.channels)")
                        if let b = t.bitDepth { row("Bit depth", "\(b)-bit") }
                        row("Duration", formatTime(t.durationMs))
                        row("Size", ByteCountFormatter.string(fromByteCount: t.fileSize, countStyle: .file))
                        row("Tags", !t.libraryOnlyFields.isEmpty ? "Edited in Seemless's library only" : (t.tagsWrittenToFile ? "Edited in the file" : "From the file"))
                        if let d = t.tagsFixedAt { row("Auto Fix Tags", "Fixed \(d.formatted(date: .abbreviated, time: .omitted))") }
                    }
                    if let k = t.catalogue?.credits { credits(k) }
                    if let d = t.download {
                        Section("Download") {
                            row("Provider", d.source)
                            if let f = d.convertedFrom { row("Converted from", f) }
                            if let l = d.license { row("Licence", l) }
                            if let u = d.pageURL.flatMap(URL.init(string:)) { Link("Open at \(d.source)", destination: u) }
                        }
                    }
                    Section("Catalogue") {
                        if let c = t.catalogue {
                            if let d = c.releaseDay { row("Released", CatalogueItemView.day(d)) }
                            if let e = c.explicit { row("Explicit", e ? "Yes" : "No") }
                            if let r = c.copyright { row("Copyright", r) }
                            if let u = AppleMusicLinkList.tidy(c.trackURL ?? c.albumURL) { Button { AppleMusicLinks.copy(u) } label: { Label("Copy Apple Music Link", systemImage: "link") } }
                        }
                        ForEach([TagField.title, .artist, .album, .albumArtist].filter { t.provenance[$0.rawValue] != nil }, id: \.self) { f in
                            row("\(RecognitionResultView.fieldName(f)) from", t.provenance[f.rawValue] == Track.manual ? "You" : t.provenance[f.rawValue] ?? "")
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

    @ViewBuilder private func credits(_ k: SongCredits) -> some View {
        Section {
            if !k.songwriters.isEmpty { row("Written by", k.songwriters.joined(separator: ", ")) }
            if !k.producers.isEmpty { row("Produced by", k.producers.joined(separator: ", ")) }
            ForEach(k.others, id: \.self) { row($0.role, $0.name) }
            if let l = k.label { row("Label", l) }
            if !k.isrcs.isEmpty { row("ISRC", k.isrcs.joined(separator: ", ")) }
            if let u = k.upc { row("UPC", u) }
        } header: { Text("Credits") } footer: { Text("From \(k.source)") }
    }

    private func row(_ k: String, _ v: String, from source: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k); Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(v).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.trailing)
                if let source { Text(source == Track.manual ? "Edited by you" : source).font(.caption2).foregroundStyle(Theme.secondaryText) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("songInfo.\(k)")
    }

    private func keyName(_ m: MixAnalysis) -> String {
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        return m.keyConfidence < 0.1 ? "Unclear" : "\(names[m.keyRoot]) \(m.keyMinor ? "minor" : "major")"
    }
}

