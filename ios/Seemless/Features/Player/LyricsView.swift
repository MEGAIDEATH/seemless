import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// Lyrics for the playing song: synced lines highlight and follow playback (the position is the
/// song's own, so lines stay right through seamless loops), unsynced lyrics read as text. Lyrics can
/// come from the file, an imported .lrc/.txt, or — only with permission — LRCLIB.
/// Lyrics for the playing song, shown inside Now Playing: synced lines follow playback, the line being
/// sung large and bright, the lines around it smaller in emphasis and softly blurred with distance (no
/// blur with Reduce Motion); tapping a line seeks to it. Unsynced lyrics read as text. Lyrics come from
/// the file, an imported .lrc/.txt, or (only with the user's separate permission) LRCLIB; nothing is
/// fetched without that permission and nothing is invented when there are none.
struct LyricsPanel: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let trackId: UUID
    var secondary: Color = .white.opacity(0.6)
    @State private var importing = false
    @State private var searching = false
    @State private var message: String?
    @State private var askPermission = false
    /// The synced line being sung (-1: none).
    @State private var active = -1

    var body: some View {
        Group {
            if let t = library.track(trackId), let doc = library.lyricsDocument(t), !doc.lines.isEmpty {
                lyrics(doc, t)
            } else {
                empty
            }
        }
        .overlay(alignment: .bottomTrailing) { actions.padding(.trailing, 4).padding(.bottom, 4) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "lrc") ?? .plainText, .plainText, .text]) { r in
            guard case .success(let url) = r else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                message = "The file could not be read."; return
            }
            library.setUserLyrics(trackId, text, source: LrcParser.looksLikeLrc(text) ? .externalLrc : .externalTxt)
        }
        .alert("Look up lyrics online?", isPresented: $askPermission) {
            Button("Allow") { library.settings.onlineLyrics = true; onlineLookup() }
            Button("Not Now", role: .cancel) {}
        } message: { Text("Seemless will send this song's title, artist, album and length to LRCLIB (lrclib.net) to find lyrics. No audio is sent. You can turn this off in Settings.") }
        .alert("Lyrics", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
        .overlay { if searching { ProgressView("Searching LRCLIB…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
    }

    private var actions: some View {
        Menu {
            Button { importing = true } label: { Label("Import .lrc or .txt", systemImage: "square.and.arrow.down") }
            Button { onlineLookup() } label: { Label("Find Lyrics Online (LRCLIB)", systemImage: "globe") }
            if library.track(trackId)?.userLyrics != nil {
                Button(role: .destructive) { library.setUserLyrics(trackId, nil, source: nil) } label: { Label("Remove Imported Lyrics", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "text.quote").font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(Circle().fill(.white.opacity(0.2)))
        }
        .accessibilityLabel("Lyrics options")
        .accessibilityIdentifier("lyrics.options")
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(secondary)
            Text("No lyrics for this song").font(.headline)
            Text("Lyrics in the file or an imported .lrc or .txt file show here.").font(.subheadline).foregroundStyle(secondary).multilineTextAlignment(.center)
            HStack {
                Button("Import File") { importing = true }.buttonStyle(.bordered)
                Button("Find Online") { onlineLookup() }.buttonStyle(.bordered)
            }
            .tint(.white)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("lyrics.empty")
    }

    @ViewBuilder private func lyrics(_ doc: LyricsDocument, _ t: Track) -> some View {
        let rtl = doc.isRtl
        if doc.synced {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: rtl ? .trailing : .leading, spacing: 22) {
                        ForEach(Array(doc.lines.enumerated()), id: \.offset) { i, line in
                            let distance = active < 0 ? 2 : abs(i - active)
                            Group {
                                if i == active, !line.text.isEmpty { SungLine(clock: player.clock, line: line.text, words: doc.words(i)) } else { Text(line.text.isEmpty ? "♪" : line.text) }
                            }
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(i == active ? Color.white : Color.white.opacity(distance == 1 ? 0.45 : 0.3))
                                .blur(radius: reduceMotion || i == active ? 0 : min(Double(distance), 3) * 0.9)
                                .animation(.easeInOut(duration: 0.3), value: active)
                                .multilineTextAlignment(rtl ? .trailing : .leading)
                                .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
                                .id(i)
                                .onTapGesture { if player.current?.id == t.id, let ms = line.timeMs { player.seek(toMs: ms) } }
                                .accessibilityAddTraits(i == active ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 4).padding(.vertical, 120)
                    Text(doc.source.label + (doc.hasWordTimes ? "" : " · word timing estimated")).font(.caption).foregroundStyle(secondary).padding(.bottom)
                }
                .scrollIndicators(.hidden)
                // the lines are redrawn only when the song reaches another one
                .onReceive(player.clock.$positionMs) { ms in
                    let i = player.current?.id == t.id ? doc.indexAt(ms) : -1
                    if i != active { active = i }
                }
                .onChange(of: active) { i in if i >= 0 { withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(i, anchor: .center) } } }
            }
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        } else {
            ScrollView {
                Text(doc.lines.map(\.text).joined(separator: "\n"))
                    .font(.title3.weight(.semibold)).lineSpacing(8).foregroundStyle(.white)
                    .multilineTextAlignment(rtl ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
                    .padding()
                    .textSelection(.enabled)
                Text(doc.source.label).font(.caption).foregroundStyle(secondary).padding(.bottom)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func onlineLookup() {
        guard library.settings.onlineLyrics else { askPermission = true; return }
        guard let t = library.track(trackId) else { return }
        searching = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try OnlineLyrics.lookup(t) }
            DispatchQueue.main.async {
                searching = false
                switch r {
                case .success(let f?): library.setUserLyrics(trackId, f.synced ?? f.plain, source: .online)
                case .success(nil): message = "LRCLIB has no lyrics for this song."
                case .failure(let e): message = "Lyrics could not be fetched: \(e.localizedDescription)"
                }
            }
        }
    }
}

/// The line being sung: every word brightens as it is sung. Only this line follows the clock.
private struct SungLine: View {
    @ObservedObject var clock: PlaybackClock
    let line: String
    let words: [LyricWord]

    private var text: Text {
        let now = clock.positionMs + 60
        var all = Text("")
        for w in words {
            let light: Double = 0.4 + 0.6 * Double(w.sung(now))
            all = all + Text(w.text).foregroundColor(Color.white.opacity(light))
        }
        return all
    }

    var body: some View {
        if words.isEmpty { Text(line) }
        else {
            text.accessibilityLabel(line)
        }
    }
}
