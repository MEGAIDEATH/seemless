import SwiftUI
import SeemlessCore

/// The one button a page of the Library has: three dots with everything about how the page is shown (grid or list, only
/// favourites, order), selecting several, and what the page adds itself.
struct PageMenu<Extra: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    /// "albums": the menu is "albums.menu", its entries "albums.layout", "albums.filter", "albums.select".
    let id: String
    var layout: Binding<PlaylistLayout>? = nil
    var favorites: Binding<Bool>? = nil
    var sort: SortSection? = nil
    var sortKeys: [SortKey]? = nil
    var select: (() -> Void)? = nil
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        let filtered = favorites?.wrappedValue == true
        Menu {
            extra()
            Section {
                if let select {
                    Button { withAnimation { select() } } label: { Label("Select", systemImage: "checkmark.circle") }.accessibilityIdentifier("\(id).select")
                }
                if let layout {
                    let isGrid = layout.wrappedValue == .grid
                    Button { layout.wrappedValue = isGrid ? .list : .grid } label: { Label(isGrid ? "Show as List" : "Show as Grid", systemImage: isGrid ? "list.bullet" : "square.grid.2x2") }
                        .accessibilityIdentifier("\(id).layout")
                }
                if let favorites {
                    Toggle(isOn: favorites) { Label("Favourites Only", systemImage: "heart") }.accessibilityIdentifier("\(id).filter")
                }
                if let sort { SortMenu(section: sort, available: sortKeys, titled: true) }
            }
        } label: { Image(systemName: filtered ? "ellipsis.circle.fill" : "ellipsis.circle") }
        .accessibilityLabel(filtered ? "More, showing only favourites" : "More")
        .accessibilityIdentifier("\(id).menu")
    }
}

extension PageMenu where Extra == EmptyView {
    init(id: String, layout: Binding<PlaylistLayout>? = nil, favorites: Binding<Bool>? = nil, sort: SortSection? = nil, sortKeys: [SortKey]? = nil, select: (() -> Void)? = nil) {
        self.init(id: id, layout: layout, favorites: favorites, sort: sort, sortKeys: sortKeys, select: select, extra: { EmptyView() })
    }
}

/// Says that only favourites are shown, and ends it with a tap. The filter itself is in the menu, where it could be forgotten.
struct FavoritesChip: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Binding var on: Bool
    var body: some View {
        if on {
            Button { withAnimation { on = false } } label: {
                HStack(spacing: 6) { Image(systemName: "heart.fill"); Text("Favourites Only"); Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 12).frame(minHeight: 32).background(Capsule().fill(Theme.accent.opacity(0.14))).contentShape(Capsule())
            }
            .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Showing only favourites. Show all").accessibilityIdentifier("favourites.chip")
        }
    }
}
