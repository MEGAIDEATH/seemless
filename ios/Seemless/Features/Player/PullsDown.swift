import SwiftUI
import UIKit

/// Pulling the player down closes it. From iOS 18 the screen shrinks back into the mini player and follows the finger by
/// itself: nothing here may stand in the way of that, so the app only watches the finger there, and closes the player if
/// iOS did not. Before that the player's own gesture moves it.
struct PullsDown<G: Gesture>: ViewModifier {
    let before18: G
    let close: () -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.gesture(PullWatcher(close: close)) } else { content.simultaneousGesture(before18) }
    }
}

@available(iOS 18, *)
private struct PullWatcher: UIGestureRecognizerRepresentable {
    let close: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Watcher { Watcher() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1; g.cancelsTouchesInView = false; g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        guard g.state == .ended else { return }
        let way: CGPoint = g.translation(in: nil), speed: CGPoint = g.velocity(in: nil)
        let far: Bool = way.y > 180 || (way.y > 30 && speed.y > 900)
        guard far, way.y > abs(way.x) else { return }
        // iOS has had the time to close it by then; closing what is gone does nothing
        let close = close
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak view = g.view] in if view?.window != nil { close() } }
    }

    final class Watcher: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
