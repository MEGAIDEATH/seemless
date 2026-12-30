import SwiftUI
import SeemlessCore

/// Selecting several songs or albums: the mark on each, the buttons in the navigation bar, and the bar with what can
/// be done with all of them.
struct SelectionMark: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let on: Bool
    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2)
            .foregroundStyle(on ? Color.white : Theme.secondaryText, on ? Theme.accent : Theme.secondaryText)
            .background(Circle().fill(Theme.background.opacity(0.7)))
            .accessibilityHidden(true)
    }
}

struct SelectButton: View {
    @Binding var selecting: Bool
    let id: String
    let clear: () -> Void
    var body: some View {
        Button { clear(); withAnimation { selecting.toggle() } } label: {
            if selecting { Text("Done").fontWeight(.semibold) } else { Image(systemName: "checkmark.circle") }
        }
        .accessibilityLabel(selecting ? "Done" : "Select").accessibilityIdentifier(id)
    }
}

struct SelectAllButton: View {
    let all: Bool
    /// True: choose all; false: none.
    let choose: (Bool) -> Void
    var body: some View { Button(all ? "Select None" : "Select All") { choose(!all) }.accessibilityIdentifier("selection.all") }
}

struct SelectionBar: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let count: Int
    /// "Song" or "Album".
    let what: String
    /// A new playlist is called this.
    let name: String
    let trackIds: [UUID]
    /// All of them are favourites already.
    let favorite: Bool
    let onFavorite: () -> Void
    let onDone: () -> Void
    @State private var deleting = false

    private var words: String { "\(count) \(what)\(count == 1 ? "" : "s")" }

    var body: some View {
        HStack(spacing: 0) {
            AddToPlaylistMenu(title: "Playlist", systemImage: "text.badge.plus", newName: name) { trackIds }
                .labelStyle(BarLabel()).accessibilityIdentifier("selection.playlist")
            Button(action: onFavorite) { Label(favorite ? "Unfavourite" : "Favourite", systemImage: favorite ? "heart.slash" : "heart") }
                .labelStyle(BarLabel()).accessibilityIdentifier("selection.favourite")
            Button(role: .destructive) { deleting = true } label: { Label("Delete", systemImage: "trash") }
                .labelStyle(BarLabel()).foregroundStyle(.red).accessibilityIdentifier("selection.delete")
        }
        .disabled(count == 0)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
        .background(.bar)
        .confirmationDialog("Delete \(words) from Seemless?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete \(words)", role: .destructive) {
                if let c = player.current?.id, trackIds.contains(c) { player.stop() }
                library.remove(trackIds)
                onDone()
            }
        } message: {
            Text((what == "Album" ? "\(trackIds.count) song\(trackIds.count == 1 ? "" : "s") will be deleted. " : "") + "Seemless deletes its own copies of the files. Saved loops are kept.")
        }
    }

    private struct BarLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(spacing: 4) { configuration.icon.font(.title3); configuration.title.font(.caption) }
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
    }
}
