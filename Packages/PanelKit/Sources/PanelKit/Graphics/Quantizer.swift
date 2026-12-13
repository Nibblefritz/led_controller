import Foundation

/// Reduces images to a small shared palette (median cut, then k-means).
public enum Quantizer {
    public static func palette(from pixels: [RGB], colors k: Int, maxSamples: Int = 24_000) -> [RGB] {
        guard !pixels.isEmpty, k > 0 else { return [] }
        let step = max(1, pixels.count / maxSamples)
        var samples: [RGB] = []
        samples.reserveCapacity(pixels.count / step + 1)
        var i = 0
        while i < pixels.count {
            samples.append(pixels[i])
            i += step
        }
        let unique = Array(Set(samples))
        if unique.count <= k { return unique }

        var palette = medianCut(samples, k: k)
        // A few k-means passes tidy up the boxes.
        for _ in 0..<4 {
            var sums = Array(repeating: (0, 0, 0, 0), count: palette.count)
            for p in samples {
                let j = nearestIndex(p, in: palette)
                sums[j].0 += Int(p.r)
                sums[j].1 += Int(p.g)
                sums[j].2 += Int(p.b)
                sums[j].3 += 1
            }
            for j in palette.indices where sums[j].3 > 0 {
                let n = sums[j].3
                palette[j] = RGB(r: sums[j].0 / n, g: sums[j].1 / n, b: sums[j].2 / n)
            }
        }
        return Array(Set(palette))
    }

    static func medianCut(_ pixels: [RGB], k: Int) -> [RGB] {
        var boxes: [[RGB]] = [pixels]
        while boxes.count < k {
            // Split the box with the widest channel range.
            var best = -1, bestRange = -1, bestChannel = 0
            for (i, box) in boxes.enumerated() where box.count > 1 {
                let (ch, range) = widestChannel(box)
                if range > bestRange { best = i; bestRange = range; bestChannel = ch }
            }
            if best < 0 || bestRange <= 0 { break }
            let box = boxes.remove(at: best).sorted { channel($0, bestChannel) < channel($1, bestChannel) }
            let mid = box.count / 2
            boxes.append(Array(box[..<mid]))
            boxes.append(Array(box[mid...]))
        }
        return boxes.filter { !$0.isEmpty }.map { box in
            var r = 0, g = 0, b = 0
            for p in box { r += Int(p.r); g += Int(p.g); b += Int(p.b) }
            return RGB(r: r / box.count, g: g / box.count, b: b / box.count)
        }
    }

    private static func channel(_ p: RGB, _ c: Int) -> UInt8 {
        c == 0 ? p.r : (c == 1 ? p.g : p.b)
    }

    private static func widestChannel(_ box: [RGB]) -> (Int, Int) {
        var lo = [255, 255, 255], hi = [0, 0, 0]
        for p in box {
            let v = [Int(p.r), Int(p.g), Int(p.b)]
            for c in 0..<3 {
                lo[c] = min(lo[c], v[c])
                hi[c] = max(hi[c], v[c])
            }
        }
        let ranges = (0..<3).map { hi[$0] - lo[$0] }
        let c = ranges.firstIndex(of: ranges.max()!)!
        return (c, ranges[c])
    }

    public static func nearestIndex(_ p: RGB, in palette: [RGB]) -> Int {
        var best = 0, bestD = Int.max
        for (i, c) in palette.enumerated() {
            let d = p.distanceSquared(to: c)
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    public static func apply(_ palette: [RGB], to image: PixelImage) -> PixelImage {
        guard !palette.isEmpty else { return image }
        var cache: [RGB: RGB] = [:]
        var out = image
        for i in out.pixels.indices {
            let p = out.pixels[i]
            if let hit = cache[p] { out.pixels[i] = hit; continue }
            let q = palette[nearestIndex(p, in: palette)]
            cache[p] = q
            out.pixels[i] = q
        }
        return out
    }

    /// Quantizes every frame to one shared palette so colours don't flicker.
    public static func reduce(_ anim: PixelAnimation, colors: Int) -> PixelAnimation {
        let all = anim.frames.flatMap(\.pixels)
        let pal = palette(from: all, colors: colors)
        return anim.mapFrames { apply(pal, to: $0) }
    }
}
