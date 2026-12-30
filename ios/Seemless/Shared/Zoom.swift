import SwiftUI

// Pages grow out of what was tapped and shrink back into it (iOS 18 and later; before that they slide as always).
// iOS turns this into a plain fade with Reduce Motion.

private struct ZoomSpaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues {
    /// Set by a `ZoomLink` for its label: the cover in it is where the page comes from.
    var zoomSpace: Namespace.ID? {
        get { self[ZoomSpaceKey.self] }
        set { self[ZoomSpaceKey.self] = newValue }
    }
}

/// A link to a page that grows out of the cover in the label (the part with `zoomCover`).
struct ZoomLink<Destination: View, Label: View>: View {
    @Namespace private var space
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> Label
    var body: some View {
        NavigationLink { destination().zoomed(in: space) } label: { label().environment(\.zoomSpace, space) }
    }
}

private struct ZoomCover: ViewModifier {
    @Environment(\.zoomSpace) private var space
    let corner: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 18, *), let space {
            content.matchedTransitionSource(id: "zoom", in: space) { $0.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)) }
        } else { content }
    }
}

extension View {
    /// The cover a page grows out of.
    func zoomCover(_ corner: CGFloat) -> some View { modifier(ZoomCover(corner: corner)) }
    /// The parts of a page fade into each other when its switch, its layout or its kind changes.
    func sectionMove<V: Equatable>(_ value: V) -> some View { animation(.easeInOut(duration: 0.25), value: value) }
    func zoomSpace(_ space: Namespace.ID) -> some View { environment(\.zoomSpace, space) }
    @ViewBuilder func zoomed(in space: Namespace.ID) -> some View {
        if #available(iOS 18, *) { navigationTransition(.zoom(sourceID: "zoom", in: space)) } else { self }
    }
}
