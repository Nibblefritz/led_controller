import Foundation

/// Pulls colours apart so small details in a GIF stand out on the panel.
///
/// At 32×32 many GIFs turn into a mush of similar shades. This spreads the
/// brightness range (a levels stretch plus partial histogram equalisation),
/// boosts saturation so neighbouring hues differ more, and sharpens edges
/// between neighbouring pixels. Brightness statistics are taken over the
/// whole animation, so frames are treated alike and nothing flickers.
public enum ColorSeparation {
    /// `amount` 0 leaves the animation untouched; 1 is the strongest setting.
    public static func apply(_ anim: PixelAnimation, amount: Double) -> PixelAnimation {
        let a = max(0, min(1, amount))
        guard a > 0.001, !anim.frames.isEmpty else { return anim }

        let curve = toneCurve(for: anim, amount: a)
        let saturation = 1 + 0.9 * a
        let sharpen = 1.1 * a
        return anim.mapFrames { frame in
            var img = frame
            for i in img.pixels.indices {
                img.pixels[i] = adjust(img.pixels[i], curve: curve, saturation: saturation)
            }
            return unsharp(img, amount: sharpen)
        }
    }

    /// A 256-entry luminance map: mostly a stretch of the used range, with
    /// some equalisation so crowded tones get pushed apart.
    static func toneCurve(for anim: PixelAnimation, amount a: Double) -> [Double] {
        var hist = [Int](repeating: 0, count: 256)
        var total = 0
        for f in anim.frames {
            for p in f.pixels where p.maxChannel >= 4 { // skip black bars and "off" pixels
                hist[min(255, Int(p.luminance))] += 1
                total += 1
            }
        }
        let identity = (0..<256).map(Double.init)
        guard total > 0 else { return identity }

        var cdf = [Double](repeating: 0, count: 256)
        var run = 0
        for i in 0..<256 {
            run += hist[i]
            cdf[i] = Double(run) / Double(total)
        }
        let low = Double(cdf.firstIndex { $0 >= 0.02 } ?? 0)
        let high = Double(cdf.firstIndex { $0 >= 0.98 } ?? 255)
        let span = max(24, high - low) // don't blow a near-flat image up into noise

        let eqWeight = 0.55 * a
        return (0..<256).map { i in
            let x = Double(i)
            let stretched = max(0, min(255, (x - low) / span * 255))
            let equalised = cdf[i] * 255
            let target = stretched + (equalised - stretched) * eqWeight
            return x + (target - x) * a
        }
    }

    static func adjust(_ p: RGB, curve: [Double], saturation: Double) -> RGB {
        var r = Double(p.r), g = Double(p.g), b = Double(p.b)
        let l = p.luminance
        let target = curve[min(255, Int(l))]
        if l < 8 {
            // Too dark to scale; lift evenly.
            let d = target - l
            r += d; g += d; b += d
        } else {
            let k = min(4, target / l)
            r *= k; g *= k; b *= k
        }
        let nl = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r = nl + (r - nl) * saturation
        g = nl + (g - nl) * saturation
        b = nl + (b - nl) * saturation
        return RGB(r: Int(r.rounded()), g: Int(g.rounded()), b: Int(b.rounded()))
    }

    /// Sharpens against a 3×3 blur, so each pixel differs more from its neighbours.
    static func unsharp(_ img: PixelImage, amount: Double) -> PixelImage {
        guard amount > 0 else { return img }
        var out = img
        let w = img.width, h = img.height
        for y in 0..<h {
            for x in 0..<w {
                let c = img[x, y]
                if c.maxChannel < 4 { continue } // keep "off" pixels off
                var sr = 0, sg = 0, sb = 0, n = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                        let q = img[xx, yy]
                        sr += Int(q.r); sg += Int(q.g); sb += Int(q.b); n += 1
                    }
                }
                let br = Double(sr) / Double(n), bg = Double(sg) / Double(n), bb = Double(sb) / Double(n)
                out.pixels[y * w + x] = RGB(
                    r: Int((Double(c.r) + (Double(c.r) - br) * amount).rounded()),
                    g: Int((Double(c.g) + (Double(c.g) - bg) * amount).rounded()),
                    b: Int((Double(c.b) + (Double(c.b) - bb) * amount).rounded())
                )
            }
        }
        return out
    }
}
