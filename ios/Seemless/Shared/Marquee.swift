import SwiftUI
import UIKit

/// One line of text. A name longer than its place waits, then goes by slowly and follows itself without an end. It stands
/// still, cut off with dots, with Reduce Motion, Battery Saver or a hot iPhone. iOS moves the finished picture of the text by
/// itself, so the app has nothing to do for it.
struct MarqueeText: View {
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let text: String
    var style: UIFont.TextStyle = .body
    var weight: UIFont.Weight = .regular
    var color: Color = .primary
    @State private var place: CGFloat = 0
    @State private var length: CGFloat = 0

    var body: some View {
        let font = Self.font(style, weight, typeSize)
        let still = !motion.policy(reduceMotion: reduceMotion, visible: true).allowsContinuous || !MarqueeLine.allowed
        let runs = !still && place > 0 && length > place + 1
        Text(text).font(Font(font)).foregroundColor(runs ? .clear : color).lineLimit(1)
            .background(GeometryReader { g in Color.clear.onAppear { place = g.size.width }.onChange(of: g.size.width) { place = $0 } })
            .background(alignment: .leading) {
                Text(text).font(Font(font)).lineLimit(1).fixedSize().hidden()
                    .background(GeometryReader { g in Color.clear.onAppear { length = g.size.width }.onChange(of: g.size.width) { length = $0 } })
                    .frame(width: 0, alignment: .leading).accessibilityHidden(true)
            }
            .overlay {
                // a little wider than its place on the left, where the letters fade out
                if runs { MarqueeLine(text: text, font: font, color: UIColor(color), length: length).padding(.leading, -MarqueeLine.edge).allowsHitTesting(false).accessibilityHidden(true) }
            }
            // one element with the name: the parts that only measure have no words, and VoiceOver could stop at them
            .accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityAddTraits(.isStaticText)
    }

    private static func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight, _ size: DynamicTypeSize) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        return UIFont.systemFont(ofSize: base.pointSize, weight: weight)
    }
}

private struct MarqueeLine: UIViewRepresentable {
    static let edge: CGFloat = 10
    /// XCTest waits for movement to end, so there is none under test, except where it is what is looked at.
    static let allowed = !UITestSeed.isActive || ProcessInfo.processInfo.arguments.contains("-uiTestMarquee")
    let text: String
    let font: UIFont
    let color: UIColor
    let length: CGFloat
    func makeUIView(context: Context) -> MarqueeLineView { MarqueeLineView() }
    func updateUIView(_ v: MarqueeLineView, context: Context) { v.show(text, font, color, length) }
}

final class MarqueeLineView: UIView {
    private let track = UIView(), first = UILabel(), second = UILabel(), fade = CAGradientLayer()
    private var key = "", length: CGFloat = 0
    /// Between the end of the text and its next beginning; seconds of rest; points a second.
    private let gap: CGFloat = 48, rest: Double = 2, speed: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true; isUserInteractionEnabled = false
        track.addSubview(first); track.addSubview(second); addSubview(track)
        fade.startPoint = CGPoint(x: 0, y: 0.5); fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        layer.mask = fade
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal); setContentHuggingPriority(.defaultLow, for: .horizontal)
        // iOS drops the movement of apps in the background
        NotificationCenter.default.addObserver(self, selector: #selector(run), name: UIApplication.willEnterForegroundNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ text: String, _ font: UIFont, _ color: UIColor, _ length: CGFloat) {
        for l in [first, second] { l.textColor = color }
        let k = "\(text)#\(font.pointSize)#\(font.fontName)"
        guard k != key || abs(length - self.length) > 0.5 else { return }
        key = k; self.length = length
        for l in [first, second] { l.text = text; l.font = font; l.sizeToFit() }
        setNeedsLayout(); run()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = ceil(max(length, first.bounds.width)), edge = MarqueeLine.edge
        first.frame = CGRect(x: edge, y: 0, width: w, height: bounds.height)
        second.frame = CGRect(x: edge + w + gap, y: 0, width: w, height: bounds.height)
        // the animation moves the layer's transform, the frame stays
        track.bounds = CGRect(x: 0, y: 0, width: w * 2 + gap + edge, height: bounds.height)
        track.center = CGPoint(x: track.bounds.width / 2, y: bounds.height / 2)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fade.frame = bounds
        let part = bounds.width > 0 ? Double(edge / bounds.width) : 0
        fade.locations = [0, NSNumber(value: part), NSNumber(value: max(part, 1 - part * 1.6)), 1]
        CATransaction.commit()
    }

    override func didMoveToWindow() { super.didMoveToWindow(); run() }

    @objc private func run() {
        track.layer.removeAnimation(forKey: "go")
        guard window != nil, length > 0 else { return }
        let way = ceil(max(length, first.bounds.width)) + gap, seconds = Double(way / speed), whole = rest + seconds
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, 0, -way]; a.keyTimes = [0, NSNumber(value: rest / whole), 1]
        a.duration = whole; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
        track.layer.add(a, forKey: "go")
    }
}
