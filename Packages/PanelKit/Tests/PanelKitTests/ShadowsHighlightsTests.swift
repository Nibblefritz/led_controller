import XCTest
@testable import PanelKit

final class ShadowsHighlightsTests: XCTestCase {
    func ramp() -> PixelAnimation {
        var img = PixelImage(width: 32, height: 32)
        for y in 0..<32 { for x in 0..<32 { let v = (y * 32 + x) / 4; img[x, y] = RGB(r: v, g: v / 2, b: v / 3) } }
        return PixelAnimation(still: img)
    }

    func testZeroLeavesAnimationUntouched() {
        let anim = ramp()
        XCTAssertEqual(ShadowsHighlights.apply(anim, shadows: 0, highlights: 0), anim)
    }

    func testCurveStaysInOrderAndKeepsEnds() {
        for s in stride(from: -1.0, through: 1.0, by: 0.25) {
            for h in stride(from: -1.0, through: 1.0, by: 0.25) {
                let c = ShadowsHighlights.toneCurve(shadows: s, highlights: h)
                XCTAssertEqual(c[0], 0, accuracy: 0.001)
                XCTAssertEqual(c[255], 255, accuracy: 0.001)
                for i in 1..<256 { XCTAssertGreaterThanOrEqual(c[i], c[i - 1] - 0.0001, "s \(s) h \(h) at \(i)") }
            }
        }
    }

    func testShadowsLiftDarksMoreThanBrights() {
        let c = ShadowsHighlights.toneCurve(shadows: 1, highlights: 0)
        XCTAssertGreaterThan(c[64] - 64, 20)
        XCTAssertLessThan(c[230] - 230, c[64] - 64)
        XCTAssertLessThan(ShadowsHighlights.toneCurve(shadows: -1, highlights: 0)[64], 64)
    }

    func testHighlightsTonedDownMoreThanDarks() {
        let c = ShadowsHighlights.toneCurve(shadows: 0, highlights: -1)
        XCTAssertGreaterThan(170 - c[170], 20)
        XCTAssertLessThan(40 - c[40], 170 - c[170])
        XCTAssertGreaterThan(ShadowsHighlights.toneCurve(shadows: 0, highlights: 1)[170], 170)
    }

    func testBlackStaysOff() {
        var img = PixelImage(width: 4, height: 4)
        img[1, 1] = RGB(120, 60, 30)
        let out = ShadowsHighlights.apply(PixelAnimation(still: img), shadows: 1, highlights: 1).frames[0]
        XCTAssertEqual(out[0, 0], .black)
        XCTAssertNotEqual(out[1, 1], RGB(120, 60, 30))
    }

    func testOldSettingsDecodeWithNeutralSliders() throws {
        let json = #"{"mode":"pixelArt","crop":{"zoom":1,"centerX":0.5,"centerY":0.5},"pixelStrength":0.5}"#
        let s = try JSONDecoder().decode(ConversionSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.shadows, 0)
        XCTAssertEqual(s.highlights, 0)
    }
}
