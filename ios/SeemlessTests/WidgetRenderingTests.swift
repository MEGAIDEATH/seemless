import XCTest
import SwiftUI
import WidgetKit
@testable import Seemless

final class AppGroupTests: XCTestCase {
    private let base = AppGroup.configured

    private func profile(_ groups: [String]) throws -> Data {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Name": "x", "Entitlements": ["com.apple.security.application-groups": groups]], format: .xml, options: 0)
        // the property list sits inside a signed binary message
        return Data([0x30, 0x82, 0x01, 0x00, 0xFF]) + plist + Data([0x00, 0xA0, 0x3C, 0x3F])
    }

    func testRenamedGroupIsFoundInTheAppsInfoWhenTheExtensionHasNone() {
        let ids = AppGroup.candidates(own: [:], app: ["ALTAppGroups": ["group.other", base + ".TEAM123"]], profiles: [])
        XCTAssertEqual(ids, [base + ".TEAM123", base])
    }

    func testRenamedGroupIsFoundInTheProvisioningProfile() throws {
        let p = try profile([base + ".TEAM123"])
        XCTAssertEqual(AppGroup.groups(inProfile: p), [base + ".TEAM123"])
        XCTAssertEqual(AppGroup.candidates(own: nil, app: nil, profiles: [p]), [base + ".TEAM123", base])
    }

    func testAppAndExtensionAgree() throws {
        let app: [String: Any] = ["ALTAppGroups": [base + ".B", base + ".A"]]
        let inApp = AppGroup.candidates(own: app, app: app, profiles: [try profile([base + ".A"])])
        let inExtension = AppGroup.candidates(own: [:], app: app, profiles: [try profile([base + ".A"]), try profile([base + ".A"])])
        XCTAssertEqual(inApp, inExtension)
        XCTAssertEqual(inApp.first, base + ".A")
    }

    func testForeignGroupsComeLastAndDamagedProfilesAreIgnored() throws {
        XCTAssertEqual(AppGroup.candidates(own: nil, app: nil, profiles: [try profile(["group.z", "group.y"])]), [base, "group.y", "group.z"])
        XCTAssertEqual(AppGroup.groups(inProfile: Data("no profile".utf8)), [])
        XCTAssertEqual(AppGroup.groups(inProfile: Data("<?xml broken</plist>".utf8)), [])
    }
}

/// Draws every widget in every size and state. An empty frame fails.
final class WidgetRenderingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_016_400)

    @available(iOS 17.0, *)
    private static let kinds: [(String, [WidgetFamily])] = [
        (WidgetKinds.nowPlaying, [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline]),
        (WidgetKinds.recentlyPlayed, [.systemSmall, .systemMedium, .systemLarge]),
        (WidgetKinds.favoritePlaylists, [.systemSmall, .systemMedium, .systemLarge]),
        (WidgetKinds.favoriteSongs, [.systemMedium, .systemLarge]),
        (WidgetKinds.smartMix, [.systemSmall, .systemMedium]),
        (WidgetKinds.loop, [.systemSmall]),
        (WidgetKinds.loopStats, [.systemSmall, .systemMedium]),
        (WidgetKinds.discovery, [.systemSmall, .systemMedium]),
        (WidgetKinds.listening, [.systemSmall, .systemMedium]),
        (WidgetKinds.identify, [.systemSmall, .accessoryCircular]),
    ]

    @available(iOS 17.0, *)
    private func size(_ f: WidgetFamily) -> CGSize {
        switch f {
        case .systemSmall: return CGSize(width: 138, height: 138)
        case .systemMedium: return CGSize(width: 332, height: 138)
        case .systemLarge: return CGSize(width: 332, height: 350)
        case .accessoryRectangular: return CGSize(width: 160, height: 72)
        case .accessoryCircular: return CGSize(width: 72, height: 72)
        default: return CGSize(width: 234, height: 26)
        }
    }

    /// Share of pixels that differ from the background.
    @available(iOS 17.0, *)
    @MainActor private func ink(_ kind: String, _ family: WidgetFamily, _ e: SnapshotEntry) throws -> Double {
        let s = size(family)
        let r = ImageRenderer(content: WidgetContent(kind: kind, entry: e, family: family)
            .frame(width: s.width, height: s.height).background(Color.white).environment(\.colorScheme, .light))
        let cg = try XCTUnwrap(r.cgImage)
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        XCTAssertTrue(drawn)
        var different = 0
        for i in 0..<(w * h) where px[i * 4] < 235 || px[i * 4 + 1] < 235 || px[i * 4 + 2] < 235 { different += 1 }
        return Double(different) / Double(w * h)
    }

    @MainActor func testNoWidgetIsEverAnEmptyFrame() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("widgets need iOS 17") }
        var paused = WidgetSnapshot.preview
        paused.nowPlaying?.isPlaying = false
        paused.nowPlaying?.artwork = "missing.jpg"
        let states: [(String, SnapshotEntry)] = [
            ("full", SnapshotEntry(date: now, snapshot: .preview, status: .ready)),
            ("paused, artwork missing", SnapshotEntry(date: now, snapshot: paused, status: .ready)),
            ("empty library", SnapshotEntry(date: now, snapshot: WidgetSnapshot(generatedAt: now), status: .ready)),
            ("never written", SnapshotEntry(date: now, snapshot: .empty, status: .noData)),
            ("no shared storage", SnapshotEntry(date: now, snapshot: .empty, status: .noSharedStorage)),
        ]
        for (kind, families) in Self.kinds {
            for f in families {
                for (name, e) in states { XCTAssertGreaterThan(try ink(kind, f, e), 0.002, "\(kind) \(f) is blank: \(name)") }
            }
        }
    }

    /// The Artwork widget: the cover alone, over the whole widget, and a hint before anything is chosen.
    @MainActor func testArtworkWidgetIsOnlyTheCover() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("widgets need iOS 17") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = WidgetCover(id: "a:été / Ünï|x", title: "Été", subtitle: "Artist", file: "one.jpg")
        XCTAssertTrue(WidgetCovers.save([c], in: dir)); XCTAssertEqual(WidgetCovers.load(in: dir), [c])
        XCTAssertEqual(WidgetCover.id(fromHex: try XCTUnwrap(URL(string: c.url)).lastPathComponent), c.id, "the link leads back to the album")
        XCTAssertNil(WidgetCover.id(fromHex: "zz"))
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let red = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80), format: f).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 80, height: 80)) }
        func share(_ cover: WidgetCover?) throws -> Double {
            let r = ImageRenderer(content: ArtworkWidgetView(entry: CoverEntry(date: now, cover: cover, folder: dir)).frame(width: 138, height: 138).background(Color.white))
            let cg = try XCTUnwrap(r.cgImage), w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes { b in
                CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return Double((0..<(w * h)).filter { px[$0 * 4 + 1] < 200 }.count) / Double(w * h)
        }
        XCTAssertGreaterThan(try share(nil), 0.002, "a hint before the choice")
        XCTAssertGreaterThan(try share(c), 0.002, "its name while the picture is missing")
        try XCTUnwrap(red.jpegData(compressionQuality: 0.9)).write(to: try XCTUnwrap(WidgetCovers.folder(in: dir)).appendingPathComponent("one.jpg"))
        XCTAssertGreaterThan(try share(c), 0.99, "the cover from edge to edge")
    }

    func testEntryStatesAndNextUpdate() throws {
        XCTAssertEqual(SnapshotEntry.current(in: nil, now: now).status, .noSharedStorage)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let none = SnapshotEntry.current(in: dir, now: now)
        XCTAssertEqual(none.status, .noData)
        XCTAssertEqual(none.nextUpdate(), now.addingTimeInterval(900), "tried again soon")

        var s = WidgetSnapshot.preview
        s.generatedAt = now
        s.nowPlaying?.capturedAt = now; s.nowPlaying?.looping = false
        XCTAssertTrue(WidgetStore.save(s, to: dir))
        let e = SnapshotEntry.current(in: dir, now: now)
        XCTAssertEqual(e.status, .ready)
        XCTAssertEqual(e.nextUpdate(), now.addingTimeInterval(150), "when the song ends")
        XCTAssertFalse(try XCTUnwrap(s.asOf(now.addingTimeInterval(600)).nowPlaying).isPlaying, "a song that is long over is not shown as playing")
        XCTAssertEqual(s.asOf(now.addingTimeInterval(86_400)).listening.minutesToday, 0, "yesterday's minutes are not today's")

        XCTAssertNil(WidgetStore.lastRead(in: dir))
        WidgetStore.markRead(in: dir, now: now)
        XCTAssertEqual(WidgetStore.lastRead(in: dir), now)
    }

    func testBackgroundColourKeepsWhiteTextReadable() {
        for c in [UIColor.white, .yellow, .red, .black, .cyan] {
            let hex = WidgetBridge.darkHex(c), v = UInt32(hex, radix: 16) ?? 0xFFFFFF
            let back = UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
            XCTAssertGreaterThan(AccentExtraction.contrast(1, AccentExtraction.luminance(back)), 4.5, hex)
        }
    }
}
