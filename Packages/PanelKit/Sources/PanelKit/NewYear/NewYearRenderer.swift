import Foundation

/// Draws the New Year's Eve ball drop: the ball at the top with the time
/// left, then for the last ten seconds the ball slides down its pole next to
/// big numbers, then fireworks.
public enum NewYearRenderer {
    /// The ball falls for this many seconds before midnight.
    public static let dropSeconds: TimeInterval = 10
    /// Fireworks at the end of the finale clip, leaving time to upload the
    /// celebration that follows it.
    public static let finaleTail: TimeInterval = 15
    /// The fireworks repeat after this long.
    public static let celebrationLength: TimeInterval = 12

    static let gold = RGB(255, 200, 60)
    static let pole = RGB(70, 70, 90)
    static let ballRadius = 5.5
    static let dropX = 26.0
    static let topY = 6.0
    static let bottomY = 26.0

    // MARK: Clips

    /// An animation that shows the right time if it starts playing at `start`.
    public static func clip(_ clip: NewYearClip, fps: Int = 5, calendar: Calendar = .current) -> PixelAnimation {
        let year = calendar.component(.year, from: clip.target)
        let remaining = clip.target.timeIntervalSince(clip.start)
        switch clip.kind {
        case .ticking: return animation(from: remaining, to: remaining - NewYearClip.tickingLength, year: year, fps: fps)
        case .finale: return animation(from: remaining, to: -finaleTail, year: year, fps: fps)
        case .celebration: return animation(from: 0, to: -celebrationLength, year: year, fps: fps)
        }
    }

    /// Frames from `from` to `to` seconds before midnight (negative is after
    /// it). One frame a second until the ball gets moving, then `fps`.
    static func animation(from: TimeInterval, to: TimeInterval, year: Int, fps: Int) -> PixelAnimation {
        // GIF delays are in hundredths of a second.
        var t = Int((from * 100).rounded())
        let end = Int((to * 100).rounded())
        let slideStarts = Int(dropSeconds + 1) * 100
        let step = 100 / max(1, fps)
        var frames: [PixelImage] = []
        var delays: [Int] = []
        var carried = 0
        while t > end {
            let grid = t > slideStarts ? 100 : step
            // The next multiple of `grid` below t, so digits change exactly on the second.
            var next = Int((Double(t - 1) / Double(grid)).rounded(.down)) * grid
            if 100 % grid != 0 {
                let second = Int((Double(t - 1) / 100).rounded(.down)) * 100
                next = max(second, second + ((t - second - 1) / grid) * grid)
            }
            next = max(next, end)
            let length = t - next
            if length < 5, next > end {
                carried += length // too short to show; give it to the next frame
            } else {
                frames.append(frame(remaining: Double(t) / 100, year: year))
                delays.append((length + carried) * 10)
                carried = 0
            }
            t = next
        }
        return PixelAnimation(frames: frames, delays: delays)
    }

    // MARK: Frames

    /// The picture for a moment `remaining` seconds before midnight.
    public static func frame(remaining: TimeInterval, year: Int) -> PixelImage {
        if remaining <= 0 { return celebration(elapsed: -remaining, year: year) }
        let seconds = Int(remaining.rounded(.up))
        return remaining <= dropSeconds
            ? drop(remaining: remaining, seconds: seconds)
            : waiting(remaining: remaining, seconds: seconds, year: year)
    }

    private static func waiting(remaining: TimeInterval, seconds: Int, year: Int) -> PixelImage {
        var img = PixelImage()
        // In the last second before the drop the ball glides over to its pole.
        let glide = max(0, min(1, dropSeconds + 1 - remaining))
        drawBall(&img, cx: 16 + (dropX - 16) * glide, cy: topY, phase: glide > 0 ? Int((remaining * 5).rounded(.up)) : seconds)

        let days = seconds / 86400, h = seconds / 3600 % 24, m = seconds / 60 % 60, s = seconds % 60
        let blue = RGB(120, 170, 255)
        if days > 0 {
            // Three rows: the year, the days, the time.
            img.text("TO \(year)", centerX: 16, y: 13, color: blue)
            img.text("\(days) DAY\(days == 1 ? "" : "S")", centerX: 16, y: 19, color: gold)
            img.text("\(pad(h)):\(pad(m)):\(pad(s))", centerX: 16, y: 26, color: gold)
            return img
        }
        img.text("TO \(year)", centerX: 16, y: 15, color: blue)
        if h == 0 {
            // Under an hour there's room for bigger digits.
            let minutes = pad(m), secs = pad(s)
            img.text(minutes, x: 3, y: 23, font: .large, color: gold)
            img.fillRect(x: 15, y: 25, w: 2, h: 1, gold)
            img.fillRect(x: 15, y: 28, w: 2, h: 1, gold)
            img.text(secs, x: 18, y: 23, font: .large, color: gold)
        } else {
            img.text("\(pad(h)):\(pad(m)):\(pad(s))", centerX: 16, y: 24, color: gold)
        }
        return img
    }

    private static func drop(remaining: TimeInterval, seconds: Int) -> PixelImage {
        var img = PixelImage()
        img.fillRect(x: Int(dropX) - 1, y: 0, w: 2, h: 32, pole)
        let fallen = 1 - remaining / dropSeconds
        drawBall(&img, cx: dropX, cy: topY + (bottomY - topY) * fallen, phase: Int((remaining * 5).rounded(.up)))
        let color = seconds <= 3 ? RGB(255, 70, 50) : gold
        if seconds >= 10 {
            drawBig("10", on: &img, centerX: 10, scale: 2, color: color)
        } else {
            drawBig("\(seconds)", on: &img, centerX: 10, scale: 3, color: color)
        }
        return img
    }

    private static func celebration(elapsed: TimeInterval, year: Int) -> PixelImage {
        var img = PixelImage()
        if elapsed < 0.2 { img.fill(RGB(255, 240, 200)); return img } // flash at midnight
        drawFireworks(&img, elapsed: elapsed)
        let colors = [gold, RGB(255, 90, 160), RGB(90, 210, 255), RGB(130, 255, 120)]
        let i = Int(elapsed / 1.0)
        outlined("HAPPY", on: &img, y: 3, font: .small, color: .white)
        outlined("NEW YEAR", on: &img, y: 10, font: .small, color: .white)
        outlined(String(year), on: &img, y: 20, font: .large, color: colors[i % colors.count])
        return img
    }

    // MARK: Pieces

    private static func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    /// A crystal ball: shaded facets, a few of which sparkle each phase.
    private static func drawBall(_ img: inout PixelImage, cx: Double, cy: Double, phase: Int) {
        let facets = [RGB(255, 120, 200), RGB(120, 200, 255), RGB(255, 220, 110), RGB(170, 140, 255)]
        // Snap to pixels so the ball keeps its shape while it moves.
        let left = Int((cx - ballRadius).rounded()), top = Int((cy - ballRadius).rounded())
        for y in 0..<11 {
            for x in 0..<11 {
                let dx = Double(x) - 5, dy = Double(y) - 5
                let d = dx * dx + dy * dy
                guard d <= 30 else { continue }
                let facet = facets[(x / 2 + y / 2 * 3) % facets.count]
                let shade = d > 20 ? 0.45 : (dx + dy > 3 ? 0.65 : 0.9)
                var c = facet.scaled(shade)
                if (x * 7 + y * 13 + (phase % 5 + 5) % 5 * 3) % 15 == 0 { c = .white }
                img.set(left + x, top + y, c)
            }
        }
    }

    /// Large-font digits blown up, with the narrow "1" trimmed so "10" fits
    /// beside the ball.
    private static func drawBig(_ s: String, on img: inout PixelImage, centerX: Int, scale: Int, color: RGB) {
        let glyphs = s.map { ch -> [String] in
            let g = PixelFont.large.glyph(ch) ?? []
            return ch == "1" ? g.map { String($0.dropFirst().dropLast()) } : g
        }
        let cells = glyphs.reduce(0) { $0 + ($1.first?.count ?? 0) } + glyphs.count - 1
        var x = max(0, centerX - cells * scale / 2)
        let y = (32 - 7 * scale) / 2
        for g in glyphs {
            for (row, line) in g.enumerated() {
                for (col, c) in line.enumerated() where c == "#" {
                    img.fillRect(x: x + col * scale, y: y + row * scale, w: scale, h: scale, color)
                }
            }
            x += ((g.first?.count ?? 0) + 1) * scale
        }
    }

    /// Centred text with a black edge, readable over fireworks.
    private static func outlined(_ s: String, on img: inout PixelImage, y: Int, font: PixelFont, color: RGB) {
        let x = max(0, (32 - font.width(of: s)) / 2)
        let cells = font.cells(s, x: x, y: y)
        for (px, py) in cells {
            for oy in -1...1 { for ox in -1...1 { img.set(px + ox, py + oy, .black) } }
        }
        for (px, py) in cells { img.set(px, py, color) }
    }

    /// Bursts at fixed times that repeat every `celebrationLength`.
    private static func drawFireworks(_ img: inout PixelImage, elapsed: TimeInterval) {
        let colors = [RGB(255, 80, 80), RGB(90, 200, 255), RGB(255, 210, 70), RGB(120, 255, 120), RGB(255, 110, 230)]
        let count = 20
        let gap = celebrationLength / Double(count)
        let life = 1.8
        for i in 0..<count {
            let age = (elapsed - Double(i) * gap).truncatingRemainder(dividingBy: celebrationLength)
            guard age >= 0, age < life else { continue }
            let cx = Double((i * 11 + 4) % 30 + 1), cy = Double((i * 7 + 3) % 28 + 2)
            let p = age / life
            let radius = 9 * (1 - (1 - p) * (1 - p))
            // A few brightness steps keep the GIF's palette small.
            let color = colors[i % colors.count].scaled(p < 0.4 ? 1 : (p < 0.7 ? 0.6 : 0.3))
            for k in 0..<12 {
                let a = Double(k) / 12 * 2 * .pi
                for r in [radius, radius * 0.6] {
                    img.set(Int((cx + cos(a) * r).rounded()), Int((cy + sin(a) * r + p * p * 3).rounded()), color)
                }
            }
        }
    }
}
