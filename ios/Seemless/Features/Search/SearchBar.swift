import SwiftUI
import SeemlessCore

/// What is typed in the search bar. The bar stands at the bottom of the screen, outside the Search page.
final class SearchState: ObservableObject {
    static let shared = SearchState()
    @Published var query = ""
}

/// On Search the tabs fold into one button, back to the tab the user came from, and this bar takes their place.
struct SearchBar: View {
    static let height: CGFloat = 52
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var state = SearchState.shared
    @FocusState private var focused: Bool
    /// 0: the tabs, a wide bar with the round search button beside it. 1: one round button and the wide search bar.
    let open: Bool
    let width: CGFloat
    let backTitle: String
    let backIcon: String
    let back: () -> Void
    /// Something was typed: the results belong on the first page of Search.
    let typed: () -> Void

    var body: some View {
        let whole: CGFloat = max(width - 32, 200)
        let wide: CGFloat = whole - Self.height - 12
        HStack(spacing: 12) {
            Button { focused = false; back() } label: {
                Image(systemName: backIcon).font(.title2).foregroundStyle(Theme.accent)
                    .frame(width: open ? Self.height : wide, height: Self.height).background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1))).contentShape(Capsule())
            }
            .buttonStyle(.plain).accessibilityLabel("Back to \(backTitle)").accessibilityIdentifier("search.back")
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
                TextField("Songs and artists", text: $state.query)
                    .focused($focused).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .lineLimit(1).accessibilityIdentifier("search.field").opacity(open ? 1 : 0)
                if state.query.isEmpty {
                    inner("mic", "Identify Song", "search.identify") {
                        focused = false
                        NotificationCenter.default.post(name: .seemlessOpenRecognition, object: nil)
                    }
                } else {
                    inner("xmark.circle.fill", "Clear", "search.clear") { state.query = "" }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.leading, 16).padding(.trailing, 4)
            .frame(width: open ? wide : Self.height, height: Self.height, alignment: .leading)
            .clipShape(Capsule())
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().strokeBorder(focused ? Theme.accent : Color.primary.opacity(0.1), lineWidth: focused ? 2 : 1))
            .contentShape(Capsule())
            .onTapGesture { focused = true }
        }
        .frame(width: whole)
        .onChange(of: state.query) { q in if !q.isEmpty { typed() } }
    }

    private func inner(_ icon: String, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).foregroundStyle(Theme.secondaryText).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label).accessibilityIdentifier(id)
    }
}
