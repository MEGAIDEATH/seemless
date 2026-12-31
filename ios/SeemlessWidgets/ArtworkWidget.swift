import WidgetKit
import SwiftUI

struct CoverProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CoverEntry { CoverEntry(date: Date(), cover: WidgetCovers.load().first { $0.file != nil }) }
    func snapshot(for configuration: ChooseCoverIntent, in context: Context) async -> CoverEntry {
        guard let c = configuration.cover else { return context.isPreview ? placeholder(in: context) : CoverEntry(date: Date(), cover: nil) }
        return CoverEntry(date: Date(), cover: c.cover)
    }
    func timeline(for configuration: ChooseCoverIntent, in context: Context) async -> Timeline<CoverEntry> {
        // the list has the newest picture of the chosen one; Seemless asks for another look when it changes
        let chosen = configuration.cover?.cover
        let now = chosen.map { c in WidgetCovers.load().first { $0.id == c.id } ?? c }
        let missing = chosen != nil && now.flatMap { WidgetCovers.picture($0) } == nil
        return Timeline(entries: [CoverEntry(date: Date(), cover: now)], policy: missing ? .after(Date().addingTimeInterval(1800)) : .never)
    }
}

/// Only the cover, from edge to edge. A tap opens the album or the playlist.
struct ArtworkWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKinds.artwork, intent: ChooseCoverIntent.self, provider: CoverProvider()) { entry in
            ArtworkWidgetView(entry: entry).containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Artwork")
        .description("Only the artwork of an album or a playlist you choose.")
        .supportedFamilies([.systemSmall, .systemLarge])
        .contentMarginsDisabled()
    }
}
