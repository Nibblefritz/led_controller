import Foundation

/// Darkens or lifts the dark parts and the bright parts of a picture
/// separately, like the shadows and highlights controls in a photo editor.
///
/// Each slider runs from -1 to 1 and 0 leaves the picture alone.
/// Shadows: -1 sinks dark areas towards off, 1 lifts them so detail hidden
/// in the dark shows on the LEDs. Highlights: -1 tones bright areas down so
/// detail in them isn't blown out, 1 makes them brighter. Pure black stays
/// off, so black bars and backgrounds don't light up.
public enum ShadowsHighlights {
    public static func apply(_ anim: PixelAnimation, shadows: Double, highlights: Double) -> PixelAnimation {
        let s = max(-1, min(1, shadows)), h = max(-1, min(1, highlights))
        guard abs(s) > 0.001 || abs(h) > 0.001 else { return anim }
        let curve = toneCurve(shadows: s, highlights: h)
        return anim.mapFrames { frame in
            var img = frame
            for i in img.pixels.indices {
                img.pixels[i] = remap(img.pixels[i], curve: curve)
            }
            return img
        }
    }

    /// A 256-entry luminance map. Shadows act most around a third of full
    /// brightness, highlights around two thirds; both fade to nothing at the
    /// ends, so the curve always keeps black at 0 and white at 255. The
    /// strengths are capped where the curve would start running backwards.
    static func toneCurve(shadows s: Double, highlights h: Double) -> [Double] {
        let sScale = s > 0 ? 0.26 : 0.14 // lifting can go further than sinking
        let hScale = h < 0 ? 0.26 : 0.14 // likewise toning down vs brightening
        return (0..<256).map { i in
            let x = Double(i) / 255
            let shadowBump = x * (1 - x) * (1 - x) * 6.75 // peaks at 1 when x = 1/3
            let highlightBump = x * x * (1 - x) * 6.75    // peaks at 1 when x = 2/3
            let y = x + s * sScale * shadowBump + h * hScale * highlightBump
            return max(0, min(1, y)) * 255
        }
    }

    /// Scales the colour to the new brightness, keeping its hue.
    static func remap(_ p: RGB, curve: [Double]) -> RGB {
        let l = p.luminance
        if p.maxChannel == 0 { return p }
        let target = curve[min(255, Int(l.rounded()))]
        var r = Double(p.r), g = Double(p.g), b = Double(p.b)
        if l < 8 {
            let d = target - l
            r += d; g += d; b += d
        } else {
            let k = target / l
            r *= k; g *= k; b *= k
        }
        return RGB(r: Int(r.rounded()), g: Int(g.rounded()), b: Int(b.rounded()))
    }
}
