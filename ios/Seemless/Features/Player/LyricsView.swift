import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// Lyrics for the playing song: synced lines highlight and follow playback (the position is the
/// song's own, so lines stay right through seamless loops), unsynced lyrics read as text. Lyrics can
/// come from the file, an imported .lrc/.txt, or — only with permission — LRCLIB.
struct LyricsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    let trackId: UUID
    @State private var importing = false
    @State private var searching = false
    @State private var message: String?
    @State private var askPermission = false
    /// The synced line being sung (-1: none).
    @State private var active = -1

    var body: some View {
        NavigationStack {
            Group {
                if let t = library.track(trackId), let doc = library.lyricsDocument(t), !doc.lines.isEmpty {
                    lyrics(doc, t)
                } else {
                    empty
                }
            }
            .navigationTitle(library.track(trackId)?.title ?? "Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button { importing = true } label: { Label("Import .lrc or .txt", systemImage: "square.and.arrow.down") }
                        Button { onlineLookup() } label: { Label("Find Lyrics Online (LRCLIB)", systemImage: "globe") }
                        if library.track(trackId)?.userLyrics != nil {
                            Button(role: .destructive) { library.setUserLyrics(trackId, nil, source: nil) } label: { Label("Remove Imported Lyrics", systemImage: "trash") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
                ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } }
            }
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
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(Theme.accent)
            Text("No lyrics for this song").font(.headline)
            Text("Import an .lrc or .txt file, or look the song up on LRCLIB.").font(.subheadline).foregroundStyle(Theme.secondaryText)
            HStack {
                Button("Import File") { importing = true }.buttonStyle(.bordered)
                Button("Find Online") { onlineLookup() }.buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }

    @ViewBuilder private func lyrics(_ doc: LyricsDocument, _ t: Track) -> some View {
        let rtl = doc.isRtl
        if doc.synced {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: rtl ? .trailing : .leading, spacing: 18) {
                        ForEach(Array(doc.lines.enumerated()), id: \.offset) { i, line in
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(i == active ? Color.primary : Theme.secondaryText.opacity(i < active ? 0.5 : 1))
                                .multilineTextAlignment(rtl ? .trailing : .leading)
                                .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
                                .id(i)
                                .onTapGesture { if player.current?.id == t.id, let ms = line.timeMs { player.seek(toMs: ms) } }
                                .accessibilityAddTraits(i == active ? .isSelected : [])
                        }
                    }
                    .padding()
                    Text(doc.source.label).font(.caption).foregroundStyle(Theme.secondaryText).padding(.bottom)
                }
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
                    .font(.title3).lineSpacing(6)
                    .multilineTextAlignment(rtl ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
                    .padding()
                    .textSelection(.enabled)
                Text(doc.source.label).font(.caption).foregroundStyle(Theme.secondaryText).padding(.bottom)
            }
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
