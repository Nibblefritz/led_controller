import Foundation

/// Makes colours stronger, so pinks get pinker and reds redder, or weaker,
/// towards grey. Black stays black, and greys stay grey.
public enum Saturation {
    /// `amount` runs from -1 (grey) through 0 (unchanged) to 1 (much stronger).
    public static func apply(_ anim: PixelAnimation, amount: Double) -> PixelAnimation {
        let a = max(-1, min(1, amount))
        guard abs(a) > 0.001 else { return anim }
        let factor = a > 0 ? 1 + 1.5 * a : 1 + a
        return anim.mapFrames { frame in
            var img = frame
            for i in img.pixels.indices { img.pixels[i] = adjust(img.pixels[i], factor: factor) }
            return img
        }
    }

    static func adjust(_ p: RGB, factor: Double) -> RGB {
        let r = Double(p.r), g = Double(p.g), b = Double(p.b)
        if factor < 1 {
            // Towards the grey of the same brightness.
            let l = p.luminance
            return RGB(r: Int((l + (r - l) * factor).rounded()),
                       g: Int((l + (g - l) * factor).rounded()),
                       b: Int((l + (b - l) * factor).rounded()))
        }
        // Stronger: keep the brightest channel and push the others away from
        // it. A pink (255, 150, 200) loses green and gets pinker; a red
        // loses green and blue and gets redder. Capped where the weakest
        // channel reaches 0, so the hue never shifts.
        let top = max(r, g, b), bottom = min(r, g, b)
        guard top - bottom > 0.5 else { return p } // greys and black stay
        let f = min(factor, top / (top - bottom))
        return RGB(r: Int((top - (top - r) * f).rounded()),
                   g: Int((top - (top - g) * f).rounded()),
                   b: Int((top - (top - b) * f).rounded()))
    }
}
