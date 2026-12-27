import SwiftUI
import SeemlessCore

/// Identify Song: recognises the music playing nearby with Shazam (ShazamKit), then lets the user
/// link it to a song in the library and take its information.
struct RecognitionView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var recognition: RecognitionService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showHistory = false

    var body: some View {
        NavigationStack {
            Group {
                switch recognition.phase {
                case .idle: start
                case .explainPermission: explanation
                case .denied: denied
                case .listening(let p): listening(p)
                case .enriching(let m): VStack(spacing: 14) { ProgressView(); Text("Found “\(m.title)”. Looking up more information…").multilineTextAlignment(.center) }.padding()
                case .result(let id): RecognitionResultView(recordId: id)
                case .noMatch: message("No match", "Shazam did not recognise this music. Move closer to the sound and try again.", retry: true)
                case .failed(let s): message("Recognition did not work", s, retry: true, search: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
            .navigationTitle("Identify Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { recognition.cancel(); dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink { RecognitionHistoryView() } label: { Image(systemName: "clock.arrow.circlepath") }.accessibilityLabel("Recognised Songs")
                }
            }
        }
        .onDisappear { recognition.cancel() }
    }

    private var start: some View {
        VStack(spacing: 22) {
            Spacer()
            Button { recognition.identify() } label: {
                ZStack {
                    Circle().fill(Theme.accent).frame(width: 170, height: 170)
                    Image(systemName: "shazam.logo.fill").font(.system(size: 80)).foregroundStyle(themeObserver.palette.onAccent)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Identify Song")
            .accessibilityIdentifier("recognition.start")
            Text("Tap to identify the music playing around you").font(.headline).multilineTextAlignment(.center)
            Text("Seemless pauses its own playback while listening. Listening stops after 15 seconds or when you close this screen.")
                .font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 30)
            Spacer()
            Text("Recognition by Shazam").font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .padding()
    }

    private var explanation: some View {
        VStack(spacing: 16) {
            Image(systemName: "mic.circle").font(.system(size: 60)).foregroundStyle(Theme.accent)
            Text("Microphone access").font(.title3.weight(.bold))
            Text("To recognise a song, Seemless listens through the microphone for up to 15 seconds, only while this screen is open. Shazam turns the sound into a signature to find the song; nothing is recorded or saved, and nothing is heard in the background.")
                .multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
            Button("Continue") { recognition.identify(confirmedExplanation: true) }.buttonStyle(.borderedProminent)
            Button("Not Now") { recognition.cancel() }
        }
        .padding(28)
    }

    private var denied: some View {
        VStack(spacing: 14) {
            Image(systemName: "mic.slash").font(.system(size: 50)).foregroundStyle(Theme.secondaryText)
            Text("Microphone access is off").font(.title3.weight(.bold))
            Text("Allow the microphone for Seemless in Settings to identify songs. Everything else in Seemless works without it.")
                .multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
            Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.buttonStyle(.borderedProminent)
        }
        .padding(28)
    }

    private func listening(_ p: Double) -> some View {
        VStack(spacing: 24) {
            ListeningPulse()
            Text("Listening…").font(.title3.weight(.semibold))
            ProgressView(value: p).frame(maxWidth: 220)
            Button("Stop", role: .cancel) { recognition.cancel() }.buttonStyle(.bordered)
        }
        .padding()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Listening, \(Int(p * 100)) percent")
    }

    private func message(_ title: String, _ text: String, retry: Bool, search: Bool = false) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.title3.weight(.bold))
            Text(text).multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
            if retry { Button("Try Again") { recognition.identify() }.buttonStyle(.borderedProminent) }
            // recognition may not work in this installation: the catalogue can still be searched by name
            if search { NavigationLink("Search by Title Instead") { MetadataFetcherView(target: .search) } }
        }
        .padding(28)
    }
}

/// Concentric rings while listening (static when Reduce Motion is on).
struct ListeningPulse: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false
    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle().stroke(Theme.accent.opacity(0.5 - Double(i) * 0.15), lineWidth: 3)
                    .frame(width: 110 + CGFloat(i) * 40, height: 110 + CGFloat(i) * 40)
                    .scaleEffect(on && !reduceMotion ? 1.12 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever().delay(Double(i) * 0.2), value: on)
            }
            Image(systemName: "shazam.logo.fill").font(.system(size: 50)).foregroundStyle(Theme.accent)
        }
        .frame(height: 220)
        .onAppear { on = true }
        .accessibilityHidden(true)
    }
}

/// A recognised song and what can be done with it.
struct RecognitionResultView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var recognition: RecognitionService
    @Environment(\.openURL) private var openURL
    let recordId: UUID
    @State private var applying: Track?
    @State private var choosingTrack = false
    @State private var editing: Track?

    var body: some View {
        if let r = recognition.record(recordId) {
            let m = r.media
            let rec = recognition.reconciled[recordId]
            let linked = r.linkedTrackId.flatMap { library.track($0) }
            let candidates = RecognitionMatcher.localMatches(title: m.title, artist: m.artist, in: library.tracks)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        RemoteArtwork(url: m.artworkURL, size: 110)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.title).font(.title3.weight(.bold))
                            Text(m.artist).font(.headline).foregroundStyle(Theme.accent)
                            if let a = rec?.value(.album) ?? m.album { Text(a).font(.subheadline) }
                            Text([rec?.value(.genre) ?? m.genres.first, rec?.value(.year)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText)
                            Text("Recognised by Shazam · \(r.recognizedAt.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    if let rec, !rec.fields.isEmpty { sources(rec) }
                    if let linked {
                        Label("In your library: \(linked.title) — \(linked.displayArtist)", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                        HStack {
                            Button { player.play([linked], startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play.fill") }
                            Button { library.toggleFavorite(linked.id) } label: { Label(linked.favorite ? "Favourite" : "Add to Favourites", systemImage: linked.favorite ? "heart.fill" : "heart") }
                            Menu { ForEach(library.playlistsForPicking) { p in Button(p.name) { library.addToPlaylist(p.id, [linked.id]) } } } label: { Label("Playlist", systemImage: "text.badge.plus") }
                        }
                        .buttonStyle(.bordered)
                        HStack {
                            if rec != nil { Button { applying = linked } label: { Label("Use This Information", systemImage: "square.and.arrow.down") } }
                            Button { editing = linked } label: { Label("Edit Song Info", systemImage: "pencil") }
                        }
                        .buttonStyle(.bordered)
                        Button("Not This Song") { recognition.link(recordId, to: nil) }.font(.footnote)
                    } else {
                        Text(candidates.isEmpty ? "This song is not in your library. Seemless plays only music you have; the result is kept in Recognised Songs."
                                                : "Possibly in your library:").font(.subheadline).foregroundStyle(Theme.secondaryText)
                        ForEach(candidates) { t in
                            Button { recognition.link(recordId, to: t.id) } label: { TrackRow(track: t) }.buttonStyle(.plain)
                        }
                        Button { choosingTrack = true } label: { Label("Link to a Song in My Library…", systemImage: "link") }.buttonStyle(.bordered)
                    }
                    if let c = rec?.catalogue {
                        NavigationLink { CatalogueItemView(item: c, trackId: linked?.id) } label: { Label("Song, Album and Artist Details", systemImage: "list.bullet.rectangle") }.buttonStyle(.bordered)
                    } else {
                        NavigationLink { MetadataFetcherView(target: .query(title: m.title, artist: m.artist)) } label: { Label("Fetch Metadata", systemImage: "text.magnifyingglass") }.buttonStyle(.bordered)
                    }
                    HStack {
                        if let u = m.appleMusicURL.flatMap(URL.init(string:)) { Button { openURL(u) } label: { Label("Apple Music", systemImage: "arrow.up.right.square") } }
                        if let id = rec?.musicBrainzRecordingId, let u = URL(string: "https://musicbrainz.org/recording/\(id)") { Button { openURL(u) } label: { Label("MusicBrainz", systemImage: "arrow.up.right.square") } }
                    }
                    .font(.footnote)
                    if library.settings.onlineMetadata == false {
                        Text("Turn on Online Information (Settings › Discovery) to look up album, year and more on MusicBrainz and the iTunes catalog.").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Button("Identify Another Song") { recognition.identify() }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                }
                .padding(16)
            }
            .sheet(item: $applying) { t in if let rec { ApplyMetadataView(track: t, metadata: rec) } }
            .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
            .sheet(isPresented: $choosingTrack) { SongPicker { ids in if let id = ids.first { recognition.link(recordId, to: id) } } }
        } else {
            Text("This result was deleted.").foregroundStyle(Theme.secondaryText)
        }
    }

    private func sources(_ rec: ReconciledMetadata) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Information").font(.headline)
            ForEach(rec.fields, id: \.field) { f in
                HStack(alignment: .firstTextBaseline) {
                    Text(Self.fieldName(f.field)).frame(width: 90, alignment: .leading).foregroundStyle(Theme.secondaryText)
                    Text(f.chosen?.value ?? "").lineLimit(2)
                    Spacer()
                    Text(f.chosen?.source ?? "").font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                .font(.subheadline)
                if f.conflict {
                    Text("Sources differ: " + f.values.map { "\($0.value) (\($0.source))" }.joined(separator: ", ")).font(.caption2).foregroundStyle(.orange)
                }
            }
            if rec.uncertain { Label("MusicBrainz had several close matches; check before using this information.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    static func fieldName(_ f: TagField) -> String {
        switch f {
        case .title: return "Title"; case .artist: return "Artist"; case .album: return "Album"; case .albumArtist: return "Album artist"
        case .genre: return "Genre"; case .year: return "Year"; case .track: return "Track"; case .disc: return "Disc"; case .composer: return "Composer"
        }
    }
}

/// Image from a URL (Shazam or catalog artwork), shown only — never saved into the library.
struct RemoteArtwork: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let url: String?
    let size: CGFloat
    var corner: CGFloat = 10
    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0.replacingOccurrences(of: "{w}", with: "400").replacingOccurrences(of: "{h}", with: "400")) }) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            ZStack { Rectangle().fill(Theme.surface.opacity(2)); Image(systemName: "music.note").foregroundStyle(Theme.secondaryText) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Choose which fields to take. Fields you edited yourself are listed but not ticked.
struct ApplyMetadataView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    let track: Track
    let metadata: ReconciledMetadata
    @State private var proposals: [MetadataApplication.Proposal] = []
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ThemedForm {
                if proposals.isEmpty {
                    Text("Your song already has this information.").foregroundStyle(Theme.secondaryText)
                }
                ForEach(proposals.indices, id: \.self) { i in
                    Toggle(isOn: $proposals[i].selected) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(RecognitionResultView.fieldName(proposals[i].field)).font(.caption).foregroundStyle(Theme.secondaryText)
                            Text(proposals[i].proposed)
                            Text("now: \(proposals[i].current ?? "empty") · from \(proposals[i].source)").font(.caption2).foregroundStyle(Theme.secondaryText)
                            if proposals[i].alternatives.count > 1 {
                                Menu {
                                    ForEach(proposals[i].alternatives, id: \.self) { a in Button("\(a.value) (\(a.source))") { proposals[i].choose(a) } }
                                } label: { Label("Sources differ", systemImage: "arrow.triangle.branch").font(.caption) }
                            }
                            if proposals[i].editedByUser { Text("You edited this field yourself").font(.caption2).foregroundStyle(.orange) }
                        }
                    }
                }
            }
            .navigationTitle("Use This Information")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!proposals.contains(where: \.selected) && !savesDetails) }
            }
            .onAppear { if proposals.isEmpty { proposals = MetadataApplication.proposals(for: track, from: metadata) } }
            .alert("Song Info", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; dismiss() } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }

    /// The song's catalogue identifiers, release date and links are new, even if no field changes.
    private var savesDetails: Bool { metadata.catalogue.map { CatalogueInfo($0, savedAt: track.catalogue?.savedAt ?? Date()) != track.catalogue } ?? false }

    private func save() {
        do {
            switch try library.save(proposals, catalogue: metadata.catalogue.map { CatalogueInfo($0) }, to: track.id) {
            case .writtenToFile: message = "Saved into the file. Sources are kept with the song."
            case .savedInLibraryOnly(let reason): message = "Saved in Seemless's library only. " + reason
            case .nothingChanged: message = savesDetails ? "The catalogue details were saved with the song." : "Nothing changed."
            }
            player.refreshNowPlayingInfo()
        } catch { message = "Could not save: \(error.localizedDescription)" }
    }
}

struct RecognitionHistoryView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var recognition: RecognitionService
    var body: some View {
        ThemedList {
            if recognition.records.isEmpty { Text("Songs you identify appear here.").foregroundStyle(Theme.secondaryText) }
            ForEach(recognition.records) { r in
                NavigationLink { RecognitionResultView(recordId: r.id).navigationTitle(r.media.title) } label: {
                    HStack(spacing: 12) {
                        RemoteArtwork(url: r.media.artworkURL, size: 44)
                        VStack(alignment: .leading) {
                            Text(r.media.title).lineLimit(1)
                            Text(r.media.artist).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        if r.linkedTrackId != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("In your library") }
                    }
                }
            }
            .onDelete { for i in $0 { recognition.delete(recognition.records[i].id) } }
        }
        .listStyle(.plain)
        .navigationTitle("Recognised Songs")
    }
}
