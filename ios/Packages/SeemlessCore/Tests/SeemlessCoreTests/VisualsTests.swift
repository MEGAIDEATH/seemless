import XCTest
@testable import SeemlessCore

final class VisualsTests: XCTestCase {
    private func image(_ fill: (Int) -> (UInt8, UInt8, UInt8), count: Int = 256) -> [UInt8] {
        (0..<count).flatMap { i -> [UInt8] in let c = fill(i); return [c.0, c.1, c.2, 255] }
    }

    func testPaletteFindsTheVividColourOverGrey() {
        // 70 % grey, 30 % saturated red
        let px = image { $0 % 10 < 7 ? (128, 128, 128) : (220, 30, 40) }
        let p = ArtworkPalette.extract(rgba: px)
        XCTAssertGreaterThan(p.primary.r, 0.7); XCTAssertLessThan(p.primary.g, 0.3)
        XCTAssertLessThanOrEqual(p.deep.luminance, 0.031)
    }

    func testPaletteIsDeterministic() {
        let px = image { i in (UInt8(i % 256), UInt8((i * 7) % 256), UInt8((i * 13) % 256)) }
        XCTAssertEqual(ArtworkPalette.extract(rgba: px), ArtworkPalette.extract(rgba: px))
    }

    func testTransparentOrEmptyArtworkUsesFallback() {
        XCTAssertEqual(ArtworkPalette.extract(rgba: []), .fallback)
        XCTAssertEqual(ArtworkPalette.extract(rgba: [10, 10, 10, 0, 20, 20, 20, 0]), .fallback)
    }

    func testSingleColourArtworkStillGivesThreeColours() {
        let p = ArtworkPalette.extract(rgba: image { _ in (30, 90, 200) })
        XCTAssertNotEqual(p.primary, p.secondary)
        XCTAssertNotEqual(p.secondary, p.tertiary)
    }

    func testStarfieldIsReproducibleAndWraps() {
        let a = Starfield(count: 120, seed: 7), b = Starfield(count: 120, seed: 7)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, Starfield(count: 120, seed: 8))
        for s in a.stars {
            let p = Starfield.position(s, time: 10_000)
            XCTAssert((0..<1).contains(p.x) && (0...1).contains(p.y))
        }
        // still sky when not animated
        let s = a.stars[0]
        XCTAssertEqual(Starfield.brightness(s, time: 0, animated: false), Starfield.brightness(s, time: 99, animated: false))
    }

    func testMotionPolicy() {
        let calm = MotionPolicy(reduceMotion: true, lowPower: false, visible: true)
        XCTAssertEqual(calm.artwork(.cinematic), .off)
        XCTAssertEqual(calm.background(.nebula).mode, .artworkGradient)
        XCTAssertFalse(calm.background(.nebula).animated)
        XCTAssertEqual(calm.frameRate(), 0)

        let battery = MotionPolicy(reduceMotion: false, lowPower: true, visible: true)
        XCTAssertEqual(battery.artwork(.audioReactive), .subtle)
        XCTAssertEqual(battery.background(.cosmic).mode, .cosmic)
        XCTAssertFalse(battery.background(.cosmic).animated)

        let hidden = MotionPolicy(reduceMotion: false, lowPower: false, visible: false)
        XCTAssertFalse(hidden.allowsContinuous)

        let free = MotionPolicy(reduceMotion: false, lowPower: false, visible: true)
        XCTAssertEqual(free.artwork(.cinematic), .cinematic)
        XCTAssertTrue(free.background(.animatedGradient).animated)
        XCTAssertEqual(free.background(.staticColor).mode, .staticColor)
    }

    func testNewVisualSettingsDecodeFromOlderData() throws {
        let old = try JSONDecoder().decode(PlayerSettings.self, from: Data("{\"theme\":\"midnight\"}".utf8))
        XCTAssertEqual(old.artworkAnimation, .subtle)
        XCTAssertEqual(old.nowPlayingBackground, .artworkGradient)
        XCTAssertTrue(old.cosmicStarfield)
        var s = PlayerSettings(); s.theme = .cosmic; s.nowPlayingBackground = .nebula; s.artworkAnimation = .cinematic
        let back = try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}
