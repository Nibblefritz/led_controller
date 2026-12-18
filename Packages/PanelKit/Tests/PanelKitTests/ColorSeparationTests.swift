import XCTest
@testable import PanelKit

final class ColorSeparationTests: XCTestCase {
    /// A dull, low-contrast frame: muddy browns that differ only slightly,
    /// with a black border like a shrink-to-fit bar.
    func dullFrame() -> PixelImage {
        var img = PixelImage(width: 32, height: 32)
        for y in 0..<32 {
            for x in 4..<28 {
                let t = Double((x + y) % 8) / 7
                img[x, y] = RGB(110, 90, 70).mixed(with: RGB(135, 110, 85), t)
            }
        }
        return img
    }

    func lumaSpread(_ img: PixelImage) -> Double {
        let l = img.pixels.filter { $0.maxChannel >= 4 }.map(\.luminance)
        return (l.max() ?? 0) - (l.min() ?? 0)
    }

    func testZeroLeavesAnimationUntouched() {
        let anim = PixelAnimation(still: dullFrame())
        XCTAssertEqual(ColorSeparation.apply(anim, amount: 0), anim)
    }

    func testSpreadsColoursApartAndGrowsWithAmount() {
        let anim = PixelAnimation(still: dullFrame())
        let base = lumaSpread(anim.frames[0])
        let half = lumaSpread(ColorSeparation.apply(anim, amount: 0.5).frames[0])
        let full = lumaSpread(ColorSeparation.apply(anim, amount: 1).frames[0])
        XCTAssertGreaterThan(half, base * 2)
        XCTAssertGreaterThan(full, half)
        XCTAssertGreaterThan(ColorSeparation.apply(anim, amount: 1).frames[0].distinctColors, 4)
    }

    func testBlackBarsStayOff() {
        let out = ColorSeparation.apply(PixelAnimation(still: dullFrame()), amount: 1).frames[0]
        for y in 0..<32 {
            XCTAssertEqual(out[0, y], .black)
            XCTAssertEqual(out[31, y], .black)
        }
    }

    func testFramesShareOneToneCurve() {
        // Same pixel colour in two different frames must map to the same output,
        // or the GIF would flicker.
        var a = dullFrame(), b = dullFrame()
        b.fillRect(x: 20, y: 0, w: 8, h: 32, RGB(200, 200, 200))
        a[10, 10] = RGB(120, 100, 80); b[10, 10] = RGB(120, 100, 80)
        let curve = ColorSeparation.toneCurve(for: PixelAnimation(frames: [a, b], delays: [100, 100]), amount: 1)
        let ca = ColorSeparation.adjust(a[10, 10], curve: curve, saturation: 1.9)
        let cb = ColorSeparation.adjust(b[10, 10], curve: curve, saturation: 1.9)
        XCTAssertEqual(ca, cb)
    }

    func testOldSettingsWithoutSeparationStillDecode() throws {
        let json = #"{"mode":"pixelArt","crop":{"zoom":1,"centerX":0.5,"centerY":0.5},"pixelStrength":0.5}"#
        let s = try JSONDecoder().decode(ConversionSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.separation, 0)
    }
}
