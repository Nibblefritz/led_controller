import Foundation

/// Turns a light or white background black, so it shows as "off" on the
/// panel and the subject stands out.
///
/// The background colour is the most common light colour around the edges
/// of the picture (over every frame, so a GIF is treated the same
/// throughout). From the edges it fills inwards across pixels close to that
/// colour, so white parts inside the subject that don't touch the
/// background (eyes, teeth, a white shirt) are kept.
public enum BackgroundDarkener {
    /// `amount` 0 is off. Higher values also catch pixels further from the
    /// background colour: shadows, off-white and soft edges.
    public static func apply(_ anim: PixelAnimation, amount: Double) -> PixelAnimation {
        let a = max(0, min(1, amount))
        guard a > 0.001, let bg = backgroundColor(anim) else { return anim }
        let tolerance = 24 + 96 * a
        return anim.mapFrames { darken($0, background: bg, tolerance: tolerance) }
    }

    /// The most common light colour on the picture's edges, or nil if the
    /// edges aren't mostly light (then there's no light background to remove).
    static func backgroundColor(_ anim: PixelAnimation) -> RGB? {
        var buckets: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        var edgeCount = 0
        for frame in anim.frames {
            let rect = contentRect(frame)
            for p in edgePixels(frame, rect) {
                edgeCount += 1
                guard p.luminance >= 140 else { continue }
                let key = Int(p.r >> 4) << 8 | Int(p.g >> 4) << 4 | Int(p.b >> 4)
                var e = buckets[key] ?? (0, 0, 0, 0)
                e.count += 1; e.r += Int(p.r); e.g += Int(p.g); e.b += Int(p.b)
                buckets[key] = e
            }
        }
        guard let best = buckets.max(by: { $0.value.count < $1.value.count })?.value else { return nil }
        let bg = RGB(r: best.r / best.count, g: best.g / best.count, b: best.b / best.count)
        // Count near shades too: one light colour often spans a few buckets.
        var near = 0
        for frame in anim.frames {
            for p in edgePixels(frame, contentRect(frame)) where distance(p, bg) <= 40 { near += 1 }
        }
        // Needs a real share of the edge, not a few bright specks.
        return Double(near) >= Double(edgeCount) * 0.25 ? bg : nil
    }

    static func darken(_ img: PixelImage, background bg: RGB, tolerance: Double) -> PixelImage {
        let rect = contentRect(img)
        guard rect.w > 0, rect.h > 0 else { return img }
        var out = img
        var seen = [Bool](repeating: false, count: img.width * img.height)
        var stack: [(Int, Int)] = []
        func push(_ x: Int, _ y: Int) {
            guard x >= rect.x, y >= rect.y, x < rect.x + rect.w, y < rect.y + rect.h else { return }
            let i = y * img.width + x
            guard !seen[i] else { return }
            seen[i] = true
            if distance(img.pixels[i], bg) <= tolerance { stack.append((x, y)) }
        }
        for x in rect.x..<(rect.x + rect.w) { push(x, rect.y); push(x, rect.y + rect.h - 1) }
        for y in rect.y..<(rect.y + rect.h) { push(rect.x, y); push(rect.x + rect.w - 1, y) }
        while let (x, y) = stack.popLast() {
            out[x, y] = .black
            push(x + 1, y); push(x - 1, y); push(x, y + 1); push(x, y - 1)
        }
        return out
    }

    /// The picture without any all-black bars (from Shrink to fit), so the
    /// fill starts at the picture's own edges.
    static func contentRect(_ img: PixelImage) -> (x: Int, y: Int, w: Int, h: Int) {
        func rowOff(_ y: Int) -> Bool { (0..<img.width).allSatisfy { img[$0, y].maxChannel < 4 } }
        func colOff(_ x: Int) -> Bool { (0..<img.height).allSatisfy { img[x, $0].maxChannel < 4 } }
        var top = 0, bottom = img.height - 1, left = 0, right = img.width - 1
        while top <= bottom && rowOff(top) { top += 1 }
        while bottom >= top && rowOff(bottom) { bottom -= 1 }
        while left <= right && colOff(left) { left += 1 }
        while right >= left && colOff(right) { right -= 1 }
        return (left, top, max(0, right - left + 1), max(0, bottom - top + 1))
    }

    static func edgePixels(_ img: PixelImage, _ r: (x: Int, y: Int, w: Int, h: Int)) -> [RGB] {
        guard r.w > 0, r.h > 0 else { return [] }
        var out: [RGB] = []
        for x in r.x..<(r.x + r.w) { out.append(img[x, r.y]); if r.h > 1 { out.append(img[x, r.y + r.h - 1]) } }
        if r.h > 2 {
            for y in (r.y + 1)..<(r.y + r.h - 1) { out.append(img[r.x, y]); if r.w > 1 { out.append(img[r.x + r.w - 1, y]) } }
        }
        return out
    }

    static func distance(_ a: RGB, _ b: RGB) -> Double {
        let dr = Double(a.r) - Double(b.r), dg = Double(a.g) - Double(b.g), db = Double(a.b) - Double(b.b)
        return (dr * dr + dg * dg + db * db).squareRoot()
    }
}
