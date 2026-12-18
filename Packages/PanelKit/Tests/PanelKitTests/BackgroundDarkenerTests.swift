import XCTest
@testable import PanelKit

final class BackgroundDarkenerTests: XCTestCase {
    /// A red ball with a white "eye" on an off-white background.
    func ball(barWidth: Int = 0) -> PixelImage {
        var img = PixelImage(width: 32, height: 32)
        for y in 0..<32 {
            for x in barWidth..<(32 - barWidth) {
                img[x, y] = RGB(240, 238, 232)
            }
        }
        img.fillCircle(cx: 16, cy: 16, r: 9, RGB(200, 30, 30))
        img[14, 13] = RGB(245, 245, 245)
        img[15, 13] = RGB(245, 245, 245)
        return img
    }

    func testZeroLeavesAnimationUntouched() {
        let anim = PixelAnimation(still: ball())
        XCTAssertEqual(BackgroundDarkener.apply(anim, amount: 0), anim)
    }

    func testLightBackgroundTurnsBlackButSubjectStays() {
        let out = BackgroundDarkener.apply(PixelAnimation(still: ball()), amount: 0.5).frames[0]
        XCTAssertEqual(out[0, 0], .black)
        XCTAssertEqual(out[31, 31], .black)
        XCTAssertEqual(out[16, 16], RGB(200, 30, 30))
        // White inside the subject, not touching the background, is kept.
        XCTAssertEqual(out[14, 13], RGB(245, 245, 245))
    }

    func testWorksInsideShrinkToFitBars() {
        let out = BackgroundDarkener.apply(PixelAnimation(still: ball(barWidth: 4)), amount: 0.5).frames[0]
        XCTAssertEqual(out[4, 0], .black)
        XCTAssertEqual(out[27, 31], .black)
        XCTAssertEqual(out[16, 16], RGB(200, 30, 30))
    }

    func testDarkPictureIsLeftAlone() {
        var img = PixelImage(width: 32, height: 32, fill: RGB(20, 30, 60))
        img.fillCircle(cx: 16, cy: 16, r: 6, RGB(250, 250, 250))
        let anim = PixelAnimation(still: img)
        XCTAssertEqual(BackgroundDarkener.apply(anim, amount: 1), anim)
    }

    func testMoreAmountCatchesShadedBackground() {
        var img = ball()
        // A grey shadow under the ball, touching the background.
        img.fillRect(x: 8, y: 26, w: 16, h: 3, RGB(185, 182, 176))
        let low = BackgroundDarkener.apply(PixelAnimation(still: img), amount: 0.1).frames[0]
        let high = BackgroundDarkener.apply(PixelAnimation(still: img), amount: 1).frames[0]
        XCTAssertNotEqual(low[16, 27], .black)
        XCTAssertEqual(high[16, 27], .black)
    }

    func testOldSettingsDecodeWithBackgroundOff() throws {
        let json = #"{"mode":"pixelArt","crop":{"zoom":1,"centerX":0.5,"centerY":0.5},"pixelStrength":0.5}"#
        XCTAssertEqual(try JSONDecoder().decode(ConversionSettings.self, from: Data(json.utf8)).darkBackground, 0)
    }
}
