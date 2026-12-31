import AppIntents
import SwiftUI
import WidgetKit

// The Artwork widget: nothing but the cover of one album or playlist, chosen by holding the widget › Edit Widget.
// The app keeps a list of what can be chosen and a small cover of each in the shared folder, so that a choice shows at once,
// also while Seemless is closed. The covers in use get a sharp picture the next time Seemless is open.

/// An album or a playlist the Artwork widget can show.
struct WidgetCover: Codable, Hashable, Identifiable {
    /// "a:" and the album, or "p:" and the playlist.
    var id: String
    var title: String
    var subtitle: String
    /// File name of the small cover; nil without artwork.
    var file: String?

    /// seemless://cover/… with the id as hexadecimal digits, because names of albums hold any sign.
    var url: String { "seemless://cover/" + id.utf8.map { String(format: "%02x", $0) }.joined() }
    static func id(fromHex hex: String) -> String? {
        var bytes: [UInt8] = [], rest = Substring(hex)
        guard rest.count % 2 == 0 else { return nil }
        while !rest.isEmpty {
            guard let b = UInt8(rest.prefix(2), radix: 16) else { return nil }
            bytes.append(b); rest = rest.dropFirst(2)
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

enum WidgetCovers {
    static let folderName = "Covers", listName = "covers.json", sharpPrefix = "L-"

    static func folder(in dir: URL? = WidgetStore.container) -> URL? {
        guard let u = dir?.appendingPathComponent(folderName, isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func load(in dir: URL? = WidgetStore.container) -> [WidgetCover] {
        guard let f = folder(in: dir), let d = try? Data(contentsOf: f.appendingPathComponent(listName)) else { return [] }
        return (try? JSONDecoder().decode([WidgetCover].self, from: d)) ?? []
    }
    @discardableResult static func save(_ l: [WidgetCover], in dir: URL? = WidgetStore.container) -> Bool {
        guard let f = folder(in: dir), let d = try? JSONEncoder().encode(l) else { return false }
        return WidgetStore.write(d, to: f.appendingPathComponent(listName))
    }
    /// The sharp picture when there is one, else the small one.
    static func picture(_ c: WidgetCover, in dir: URL? = WidgetStore.container) -> URL? {
        guard let name = c.file, let f = folder(in: dir) else { return nil }
        return [sharpPrefix + name, name].map { f.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

@available(iOS 17.0, *)
struct CoverEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Album or Playlist"
    static var defaultQuery = CoverQuery()
    let id: String
    let cover: WidgetCover
    init(_ c: WidgetCover) { id = c.id; cover = c }
    var displayRepresentation: DisplayRepresentation {
        if let u = WidgetCovers.picture(cover) { return DisplayRepresentation(title: "\(cover.title)", subtitle: "\(cover.subtitle)", image: .init(url: u)) }
        return DisplayRepresentation(title: "\(cover.title)", subtitle: "\(cover.subtitle)")
    }
}

@available(iOS 17.0, *)
struct CoverQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [CoverEntity] {
        let wanted = Set(identifiers)
        return WidgetCovers.load().filter { wanted.contains($0.id) }.map { CoverEntity($0) }
    }
    func entities(matching string: String) async throws -> [CoverEntity] {
        WidgetCovers.load().filter { $0.title.localizedStandardContains(string) || $0.subtitle.localizedStandardContains(string) }.map { CoverEntity($0) }
    }
    func suggestedEntities() async throws -> [CoverEntity] { WidgetCovers.load().map { CoverEntity($0) } }
}

@available(iOS 17.0, *)
struct ChooseCoverIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose Artwork"
    static var description = IntentDescription("The album or playlist whose artwork the widget shows.")
    @Parameter(title: "Album or Playlist") var cover: CoverEntity?
    init() {}
}

@available(iOS 17.0, *)
struct CoverEntry: TimelineEntry {
    let date: Date
    let cover: WidgetCover?
    /// Another folder in tests.
    var folder: URL? = WidgetStore.container
}

@available(iOS 17.0, *)
struct ArtworkWidgetView: View {
    let entry: CoverEntry
    var body: some View {
        Group {
            if let c = entry.cover, let u = WidgetCovers.picture(c, in: entry.folder), let i = UIImage(contentsOfFile: u.path) {
                Color.clear.overlay { picture(Image(uiImage: i)).scaledToFill() }.clipped()
                    .accessibilityElement().accessibilityLabel(c.title)
            } else if let c = entry.cover {
                message("music.note", c.title)
            } else {
                message("photo", "Hold this widget, tap Edit Widget and choose an album or a playlist")
            }
        }
        .widgetURL(entry.cover.flatMap { URL(string: $0.url) })
    }

    private func message(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title).foregroundStyle(WidgetStyle.accent)
            Text(text).font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// On a tinted Home Screen iOS paints images in one colour unless they ask to keep their own.
    @ViewBuilder private func picture(_ i: Image) -> some View {
        if #available(iOS 18.0, *) { i.resizable().widgetAccentedRenderingMode(.fullColor) } else { i.resizable() }
    }
}
