import WidgetKit
import SwiftUI
import ActivityKit

/// Receive from Computer on the lock screen and in the Dynamic Island.
struct ReceivingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReceivingAttributes.self) { ctx in
            HStack(spacing: 14) {
                icon(ctx.state).font(.title).frame(width: 38)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(ctx.state.name).font(.headline).lineLimit(1)
                        Spacer(minLength: 6)
                        percent(ctx.state).font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    if let f = ctx.state.fraction { ProgressView(value: min(max(f, 0), 1)).tint(.accentColor) }
                    Text(ctx.state.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding()
            .widgetURL(URL(string: "seemless://receive"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { icon(ctx.state).font(.title2) }
                DynamicIslandExpandedRegion(.trailing) { percent(ctx.state).font(.headline.monospacedDigit()) }
                DynamicIslandExpandedRegion(.center) { Text(ctx.state.name).font(.subheadline.weight(.semibold)).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        if let f = ctx.state.fraction { ProgressView(value: min(max(f, 0), 1)).tint(.accentColor) }
                        Text(ctx.state.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } compactLeading: { icon(ctx.state) } compactTrailing: { percent(ctx.state).font(.caption2.monospacedDigit()) } minimal: { icon(ctx.state) }
            .widgetURL(URL(string: "seemless://receive"))
        }
    }

    private func icon(_ s: ReceivingAttributes.ContentState) -> some View {
        let n: String
        switch s.step {
        case .waiting: n = "desktopcomputer"
        case .arriving: n = "arrow.down.circle.fill"
        case .adding: n = "music.note.list"
        case .done: n = "checkmark.circle.fill"
        case .problem: n = "exclamationmark.triangle.fill"
        }
        return Image(systemName: n).foregroundStyle(.tint)
    }
    @ViewBuilder private func percent(_ s: ReceivingAttributes.ContentState) -> some View {
        if let f = s.fraction { Text("\(Int((min(max(f, 0), 1) * 100).rounded()))%") } else { Text("") }
    }
}
