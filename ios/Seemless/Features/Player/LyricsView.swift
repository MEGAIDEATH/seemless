import SwiftUI
import SeemlessCore

/// Lyrics embedded in the song's file. LRC timestamps ("[01:23.45]") are hidden for reading.
struct LyricsView: View {
    @Environment(\.dismiss) private var dismiss
    let track: Track

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(cleaned)
                    .font(.title3)
                    .lineSpacing(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
            }
            .navigationTitle(track.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
        }
    }

    private var cleaned: String {
        (track.lyrics ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = Substring(line)
            while l.hasPrefix("["), let close = l.firstIndex(of: "]") { l = l[l.index(after: close)...] }
            return String(l)
        }.joined(separator: "\n")
    }
}
