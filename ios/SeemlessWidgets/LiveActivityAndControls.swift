import WidgetKit
import SwiftUI
import ActivityKit
import AppIntents

struct NowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlayingAttributes.self) { ctx in
            HStack(spacing: 12) {
                Image(systemName: ctx.state.looping ? "infinity" : "music.note").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.state.title).font(.headline).lineLimit(1)
                    Text(ctx.state.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    progress(ctx.state)
                }
                Button(intent: PlayPauseIntent()) { Image(systemName: ctx.state.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
                    .buttonStyle(.plain)
            }
            .padding()
            .widgetURL(URL(string: "seemless://nowplaying"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: ctx.state.looping ? "infinity" : "music.note").foregroundStyle(.tint) }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: PlayPauseIntent()) { Image(systemName: ctx.state.isPlaying ? "pause.fill" : "play.fill") }.buttonStyle(.plain)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(ctx.state.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(ctx.state.artist ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) { progress(ctx.state) }
            } compactLeading: {
                Image(systemName: ctx.state.looping ? "infinity" : "music.note").foregroundStyle(.tint)
            } compactTrailing: {
                Image(systemName: ctx.state.isPlaying ? "waveform" : "pause.fill")
            } minimal: {
                Image(systemName: ctx.state.looping ? "infinity" : "music.note")
            }
            .widgetURL(URL(string: "seemless://nowplaying"))
        }
    }

    @ViewBuilder private func progress(_ s: NowPlayingAttributes.ContentState) -> some View {
        let dur = Double(max(s.durationMs, 1)) / 1000
        if let start = s.startedAt, s.isPlaying, !s.looping {
            ProgressView(timerInterval: start...start.addingTimeInterval(dur), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
        } else {
            ProgressView(value: min(Double(s.positionMs) / 1000, dur), total: dur)
        }
    }
}

@available(iOS 18.0, *)
struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "SeemlessPlayPauseControl") {
            ControlWidgetButton(action: PlayPauseIntent()) {
                Label("Seemless", systemImage: "playpause.fill")
            }
        }
        .displayName("Play or Pause")
        .description("Plays or pauses Seemless.")
    }
}

@available(iOS 18.0, *)
struct BatterySaverControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool { BatterySaverShare.isOn() }
    }
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: BatterySaverShare.controlKind, provider: Provider()) { on in
            ControlWidgetToggle("Seemless Battery Saver", isOn: on, action: SetBatterySaverIntent()) { isOn in
                Label(isOn ? "On" : "Off", systemImage: isOn ? "leaf.fill" : "leaf")
            }
            .tint(.green)
        }
        .displayName("Battery Saver")
        .description("Turns Seemless's Battery Saver on or off.")
    }
}

@available(iOS 18.0, *)
struct IdentifyControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "SeemlessIdentifyControl") {
            ControlWidgetButton(action: OpenIdentifyIntent()) {
                Label("Identify Song", systemImage: "shazam.logo.fill")
            }
        }
        .displayName("Identify Song")
        .description("Opens Identify Song in Seemless. Listening starts only when you tap Listen.")
    }
}
