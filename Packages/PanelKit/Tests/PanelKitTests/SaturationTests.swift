import XCTest
@testable import PanelKit

final class SaturationTests: XCTestCase {
    func testZeroLeavesAnimationUntouched() {
        let anim = PixelAnimation(still: PixelImage(width: 2, height: 2, fill: RGB(255, 150, 200)))
        XCTAssertEqual(Saturation.apply(anim, amount: 0), anim)
    }

    func testPinkGetsPinkerAndRedGetsRedder() {
        let pink = Saturation.adjust(RGB(255, 150, 200), factor: 2)
        XCTAssertEqual(pink.r, 255)
        XCTAssertLessThan(pink.g, 150)
        XCTAssertLessThan(pink.b, 200)
        XCTAssertGreaterThan(pink.b, pink.g) // still pink, not red

        let red = Saturation.adjust(RGB(200, 70, 60), factor: 2)
        XCTAssertEqual(red.r, 200)
        XCTAssertLessThan(red.g, 70)
        XCTAssertLessThan(red.b, 60)
    }

    func testStrongBoostStopsAtFullColourWithoutShiftingHue() {
        let c = Saturation.adjust(RGB(200, 100, 50), factor: 10)
        XCTAssertEqual(c.b, 0)
        XCTAssertEqual(c.r, 200)
        // Green sits a third of the way from blue to red, as before.
        XCTAssertEqual(Double(c.g), 200.0 / 3, accuracy: 1)
    }

    func testGreysAndBlackStay() {
        XCTAssertEqual(Saturation.adjust(.black, factor: 2.5), .black)
        XCTAssertEqual(Saturation.adjust(RGB(128, 128, 128), factor: 2.5), RGB(128, 128, 128))
    }

    func testMinusOneGoesGrey() {
        let out = Saturation.apply(PixelAnimation(still: PixelImage(width: 1, height: 1, fill: RGB(255, 0, 0))), amount: -1).frames[0][0, 0]
        XCTAssertEqual(out.r, out.g)
        XCTAssertEqual(out.g, out.b)
    }

    func testOldSettingsDecodeWithSaturationNeutral() throws {
        let json = #"{"mode":"pixelArt","crop":{"zoom":1,"centerX":0.5,"centerY":0.5},"pixelStrength":0.5}"#
        XCTAssertEqual(try JSONDecoder().decode(ConversionSettings.self, from: Data(json.utf8)).saturation, 0)
    }
}
