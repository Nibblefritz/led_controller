import Foundation

public struct RGB: Hashable, Codable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(r: Int, g: Int, b: Int) {
        self.r = UInt8(clamping: r)
        self.g = UInt8(clamping: g)
        self.b = UInt8(clamping: b)
    }

    /// Parses "RRGGBB" or "#RRGGBB".
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        r = UInt8((v >> 16) & 0xFF)
        g = UInt8((v >> 8) & 0xFF)
        b = UInt8(v & 0xFF)
    }

    public static let black = RGB(0, 0, 0)
    public static let white = RGB(255, 255, 255)

    public var hex: String { String(format: "%02X%02X%02X", r, g, b) }

    /// Perceived brightness from 0 to 255.
    public var luminance: Double {
        0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
    }

    public var maxChannel: UInt8 { max(r, g, b) }

    public func scaled(_ f: Double) -> RGB {
        RGB(r: Int((Double(r) * f).rounded()), g: Int((Double(g) * f).rounded()), b: Int((Double(b) * f).rounded()))
    }

    /// Linear blend: t = 0 gives self, t = 1 gives other.
    public func mixed(with other: RGB, _ t: Double) -> RGB {
        let t = max(0, min(1, t))
        return RGB(
            r: Int((Double(r) + (Double(other.r) - Double(r)) * t).rounded()),
            g: Int((Double(g) + (Double(other.g) - Double(g)) * t).rounded()),
            b: Int((Double(b) + (Double(other.b) - Double(b)) * t).rounded())
        )
    }

    public func adding(_ o: RGB) -> RGB {
        RGB(r: Int(r) + Int(o.r), g: Int(g) + Int(o.g), b: Int(b) + Int(o.b))
    }

    /// Brightens dark colours so they still show up on an LED panel, where
    /// anything near black is simply off. Keeps the hue.
    public func ledVisible(minimumPeak: UInt8 = 150) -> RGB {
        let peak = maxChannel
        if peak >= minimumPeak { return self }
        if peak < 8 { return RGB(minimumPeak, minimumPeak, minimumPeak) }
        return scaled(Double(minimumPeak) / Double(peak))
    }

    func distanceSquared(to o: RGB) -> Int {
        let dr = Int(r) - Int(o.r), dg = Int(g) - Int(o.g), db = Int(b) - Int(o.b)
        return dr * dr * 2 + dg * dg * 4 + db * db * 3
    }
}

/// A grid of RGB pixels, row by row from the top left.
public struct PixelImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [RGB]

    public init(width: Int = 32, height: Int = 32, fill: RGB = .black) {
        self.width = width
        self.height = height
        pixels = Array(repeating: fill, count: width * height)
    }

    public subscript(x: Int, y: Int) -> RGB {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    public func contains(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height
    }

    public mutating func set(_ x: Int, _ y: Int, _ c: RGB) {
        guard contains(x, y) else { return }
        pixels[y * width + x] = c
    }

    /// Blends `c` over the existing pixel by `alpha` (0...1).
    public mutating func blend(_ x: Int, _ y: Int, _ c: RGB, alpha: Double) {
        guard contains(x, y) else { return }
        self[x, y] = self[x, y].mixed(with: c, alpha)
    }

    public mutating func fill(_ c: RGB) {
        for i in pixels.indices { pixels[i] = c }
    }

    public mutating func fillRect(x: Int, y: Int, w: Int, h: Int, _ c: RGB) {
        for yy in y..<(y + h) {
            for xx in x..<(x + w) { set(xx, yy, c) }
        }
    }

    public mutating func line(x0: Int, y0: Int, x1: Int, y1: Int, _ c: RGB) {
        var x0 = x0, y0 = y0
        let dx = abs(x1 - x0), dy = -abs(y1 - y0)
        let sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1
        var err = dx + dy
        while true {
            set(x0, y0, c)
            if x0 == x1 && y0 == y1 { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x0 += sx }
            if e2 <= dx { err += dx; y0 += sy }
        }
    }

    public mutating func fillCircle(cx: Double, cy: Double, r: Double, _ c: RGB) {
        let x0 = Int((cx - r).rounded(.down)), x1 = Int((cx + r).rounded(.up))
        let y0 = Int((cy - r).rounded(.down)), y1 = Int((cy + r).rounded(.up))
        for y in y0...y1 {
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                if dx * dx + dy * dy <= r * r { set(x, y, c) }
            }
        }
    }

    /// Draws `other` at (x, y). Pixels equal to `transparent` are skipped.
    public mutating func draw(_ other: PixelImage, x: Int, y: Int, transparent: RGB? = nil) {
        for yy in 0..<other.height {
            for xx in 0..<other.width {
                let c = other[xx, yy]
                if let t = transparent, c == t { continue }
                set(x + xx, y + yy, c)
            }
        }
    }

    /// Nearest-neighbour upscale, for previews.
    public func upscaled(_ factor: Int) -> PixelImage {
        var out = PixelImage(width: width * factor, height: height * factor)
        for y in 0..<out.height {
            for x in 0..<out.width { out[x, y] = self[x / factor, y / factor] }
        }
        return out
    }

    public var distinctColors: Int { Set(pixels).count }
}

/// A sequence of frames with per-frame delays, played on a loop.
public struct PixelAnimation: Equatable, Sendable {
    public var frames: [PixelImage]
    /// Milliseconds each frame is shown.
    public var delays: [Int]

    public init(frames: [PixelImage], delays: [Int]) {
        precondition(frames.count == delays.count, "one delay per frame")
        self.frames = frames
        self.delays = delays
    }

    public init(still: PixelImage) {
        frames = [still]
        delays = [1000]
    }

    public var isStill: Bool { frames.count <= 1 }
    public var totalDuration: Int { delays.reduce(0, +) }
    public var width: Int { frames.first?.width ?? 32 }
    public var height: Int { frames.first?.height ?? 32 }

    /// The frame showing at `ms` milliseconds into the loop.
    public func frame(at ms: Int) -> PixelImage {
        guard frames.count > 1, totalDuration > 0 else { return frames.first ?? PixelImage() }
        var t = ms % totalDuration
        for (i, d) in delays.enumerated() {
            if t < d { return frames[i] }
            t -= d
        }
        return frames[frames.count - 1]
    }

    /// Joins consecutive identical frames, adding up their delays. The
    /// animation looks and lasts exactly the same.
    public func mergingDuplicateFrames() -> PixelAnimation {
        var f: [PixelImage] = []
        var d: [Int] = []
        for (frame, delay) in zip(frames, delays) {
            if let last = f.last, last == frame {
                d[d.count - 1] += delay
            } else {
                f.append(frame)
                d.append(delay)
            }
        }
        return PixelAnimation(frames: f, delays: d)
    }

    /// Keeps every `step`-th frame and gives it the delays of the frames it
    /// replaces, so the total length is unchanged.
    public func decimated(step: Int) -> PixelAnimation {
        guard step > 1, frames.count > 1 else { return self }
        var f: [PixelImage] = []
        var d: [Int] = []
        var i = 0
        while i < frames.count {
            let end = min(i + step, frames.count)
            f.append(frames[i])
            d.append(delays[i..<end].reduce(0, +))
            i = end
        }
        return PixelAnimation(frames: f, delays: d)
    }

    public func mapFrames(_ transform: (PixelImage) -> PixelImage) -> PixelAnimation {
        PixelAnimation(frames: frames.map(transform), delays: delays)
    }
}
