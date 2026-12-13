import Foundation

public enum TemperatureUnit: String, Codable, CaseIterable, Sendable {
    case fahrenheit, celsius

    public var symbol: String { self == .fahrenheit ? "°F" : "°C" }
}

/// Small deterministic random generator, so the same weather always renders
/// the same frames (and the same GIF bytes, so nothing is re-uploaded).
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func double() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// The animated weather scene: a full-panel loop with the temperature at the
/// bottom middle. Rain splashes off the digits, snow lands on them, lightning
/// strikes them, wind flows over them and the sun glints off them.
public enum WeatherScene {
    public static let frameCount = 64
    public static let frameDelay = 75

    public static func render(_ w: WeatherSnapshot, unit: TemperatureUnit, width: Int = 32, height: Int = 32) -> PixelAnimation {
        var scene = Builder(weather: w, unit: unit, width: width, height: height)
        let frames = (0..<frameCount).map { scene.frame($0) }
        return PixelAnimation(frames: frames, delays: Array(repeating: frameDelay, count: frameCount))
    }

    /// Colour of the temperature digits, from icy blue to hot red.
    public static func temperatureColor(fahrenheit f: Double) -> RGB {
        let stops: [(Double, RGB)] = [
            (0, RGB(120, 170, 255)),
            (32, RGB(170, 215, 255)),
            (50, RGB(225, 240, 255)),
            (68, RGB(255, 250, 225)),
            (80, RGB(255, 205, 90)),
            (92, RGB(255, 140, 40)),
            (104, RGB(255, 60, 30)),
        ]
        if f <= stops[0].0 { return stops[0].1 }
        for i in 1..<stops.count where f <= stops[i].0 {
            let (a, ca) = stops[i - 1], (b, cb) = stops[i]
            return ca.mixed(with: cb, (f - a) / (b - a))
        }
        return stops[stops.count - 1].1
    }

    public static func temperatureText(_ w: WeatherSnapshot, unit: TemperatureUnit) -> String {
        let v = unit == .fahrenheit ? w.temperatureF : w.temperatureC
        return "\(Int(v.rounded()))°"
    }

    struct Particle {
        var x: Int
        var phase: Int
        var period: Int
        var speed: Double
        var startY: Double
        var sway: Double
        var dim: Bool
    }

    struct Builder {
        let w: WeatherSnapshot
        let width: Int
        let height: Int
        let F = WeatherScene.frameCount
        let text: String
        let digitColor: RGB
        let digitY: Int
        var mask: Set<Int> = []
        /// Top-most digit pixel in each column (or nil).
        var columnTop: [Int?]
        var rain: [Particle] = []
        var flakes: [Particle] = []
        var streaks: [Particle] = []
        var stars: [(Int, Int, Double)] = []
        let fahrenheit: Double

        init(weather: WeatherSnapshot, unit: TemperatureUnit, width: Int, height: Int) {
            w = weather
            self.width = width
            self.height = height
            fahrenheit = weather.temperatureF
            text = WeatherScene.temperatureText(weather, unit: unit)
            digitColor = WeatherScene.temperatureColor(fahrenheit: weather.temperatureF)
            digitY = height - 9
            columnTop = Array(repeating: nil, count: width)
            let textW = PixelFont.large.width(of: text)
            for (x, y) in PixelFont.large.cells(text, x: (width - textW) / 2, y: digitY) where x >= 0 && x < width {
                mask.insert(y * width + x)
                if columnTop[x] == nil || y < columnTop[x]! { columnTop[x] = y }
            }

            var rng = SeededRandom(seed: UInt64(SkyCondition.allCases.firstIndex(of: weather.condition) ?? 0) * 7919 + 3)
            let cloudBottom = 7.0
            switch weather.condition {
            case .drizzle:
                rain = (0..<10).map { _ in Particle(x: rng.int(0..<width), phase: rng.int(0..<64), period: 32, speed: 1.2, startY: cloudBottom, sway: 0, dim: false) }
            case .rain:
                rain = (0..<20).map { _ in Particle(x: rng.int(0..<width), phase: rng.int(0..<64), period: 16, speed: 2.2, startY: cloudBottom, sway: 0, dim: rng.double() < 0.3) }
            case .heavyRain, .thunderstorm:
                rain = (0..<34).map { _ in Particle(x: rng.int(0..<width), phase: rng.int(0..<64), period: 16, speed: 2.6, startY: cloudBottom, sway: 0, dim: rng.double() < 0.35) }
            case .sleet:
                rain = (0..<10).map { _ in Particle(x: rng.int(0..<width), phase: rng.int(0..<64), period: 16, speed: 2.2, startY: cloudBottom, sway: 0, dim: false) }
                flakes = (0..<10).map { _ in Particle(x: rng.int(0..<width), phase: rng.int(0..<64), period: 64, speed: 0.45, startY: cloudBottom - 2, sway: rng.double() * 6.28, dim: false) }
            case .snow:
                flakes = (0..<26).map { _ in Particle(x: rng.int(0..<width), phase: rng.int(0..<64), period: 64, speed: 0.45, startY: cloudBottom - 3, sway: rng.double() * 6.28, dim: rng.double() < 0.4) }
            case .windy:
                streaks = (0..<9).map { _ in Particle(x: rng.int(0..<40), phase: rng.int(0..<16), period: 16, speed: 2.5, startY: Double(rng.int(2..<(height - 2))), sway: 0, dim: rng.double() < 0.4) }
            default:
                break
            }
            if !weather.isDaylight {
                stars = (0..<12).map { _ in (rng.int(0..<width), rng.int(0..<(height - 12)), rng.double()) }
            }
        }

        func isDigit(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && x < width && mask.contains(y * width + x)
        }

        /// The row a falling particle in column x stops at.
        func landingY(_ x: Int, capped: Bool) -> Int {
            guard x >= 0, x < width, let top = columnTop[x] else { return hasCaps ? height - 2 : height - 1 }
            return capped ? top - 2 : top - 1
        }

        var stormy: Bool { [.rain, .heavyRain, .thunderstorm, .drizzle, .sleet].contains(w.condition) }
        var hasCaps: Bool { w.condition == .snow || w.condition == .sleet }

        mutating func frame(_ f: Int) -> PixelImage {
            var img = PixelImage(width: width, height: height)
            let t = Double(f) / Double(F)
            drawSky(&img, f)
            drawCelestial(&img, f, t)

            // Background flakes drift behind the digits.
            for p in flakes where p.dim { drawFlake(&img, p, f, collide: false) }
            drawClouds(&img, t)

            drawDigits(&img, f, t)

            for p in flakes where !p.dim { drawFlake(&img, p, f, collide: true) }
            for p in rain { drawDrop(&img, p, f) }
            for p in streaks { drawStreak(&img, p, f) }
            if w.condition == .fog { drawFog(&img, t) }
            if w.condition == .thunderstorm { drawLightning(&img, f) }
            if hasCaps { // snow on the ground
                for x in 0..<width { img.set(x, height - 1, RGB(200, 215, 240)) }
            }
            return img
        }

        // MARK: Sky

        func skyColors() -> (RGB, RGB) {
            if !w.isDaylight {
                switch w.condition {
                case .thunderstorm: return (RGB(4, 4, 10), RGB(10, 10, 22))
                case .fog: return (RGB(14, 14, 20), RGB(24, 24, 30))
                default: return (RGB(0, 0, 8), RGB(4, 6, 28))
                }
            }
            switch w.condition {
            case .clear, .windy: return (RGB(0, 40, 120), RGB(30, 95, 170))
            case .partlyCloudy: return (RGB(10, 45, 110), RGB(40, 90, 150))
            case .cloudy: return (RGB(30, 40, 60), RGB(55, 65, 85))
            case .fog: return (RGB(45, 45, 52), RGB(60, 60, 66))
            case .snow, .sleet: return (RGB(35, 42, 60), RGB(60, 68, 90))
            case .thunderstorm: return (RGB(8, 8, 20), RGB(20, 22, 38))
            case .drizzle, .rain, .heavyRain: return (RGB(14, 22, 40), RGB(28, 38, 58))
            }
        }

        func drawSky(_ img: inout PixelImage, _ f: Int) {
            var (top, bottom) = skyColors()
            if w.condition == .thunderstorm, lightningStrength(f) > 0.5 {
                top = top.mixed(with: RGB(90, 90, 130), lightningStrength(f) * 0.7)
                bottom = bottom.mixed(with: RGB(90, 90, 130), lightningStrength(f) * 0.7)
            }
            for y in 0..<height {
                let c = top.mixed(with: bottom, Double(y) / Double(height - 1))
                for x in 0..<width { img[x, y] = c }
            }
        }

        func drawCelestial(_ img: inout PixelImage, _ f: Int, _ t: Double) {
            let showBody = [.clear, .partlyCloudy, .windy].contains(w.condition)
            if !w.isDaylight {
                if [.clear, .partlyCloudy, .windy, .cloudy].contains(w.condition) {
                    for (i, s) in stars.enumerated() {
                        let k = Double(1 + i % 3)
                        let b = 0.25 + 0.75 * max(0, sin(2 * .pi * (t * k + s.2)))
                        img.set(s.0, s.1, RGB(255, 255, 230).scaled(b))
                    }
                }
                if showBody {
                    let (cx, cy) = w.condition == .partlyCloudy ? (11.0, 8.0) : (22.0, 7.0)
                    let sky = skyColors().0
                    img.fillCircle(cx: cx, cy: cy, r: 4.6, RGB(235, 235, 200))
                    img.fillCircle(cx: cx + 2.2, cy: cy - 1.6, r: 3.8, sky)
                    if w.condition == .clear { drawShootingStar(&img, f) }
                }
                return
            }
            guard showBody else { return }
            let (cx, cy, r) = w.condition == .partlyCloudy ? (11.0, 9.0, 4.2) : (16.0, 9.5, 4.6)
            let sun = fahrenheit >= 90 ? RGB(255, 150, 30) : RGB(255, 215, 40)
            // Rays rotate a little and pulse.
            for i in 0..<12 {
                let a = 2 * .pi * (Double(i) / 12 + t / 12)
                let pulse = (i % 2 == 0 ? 1.0 : 0.0) + sin(2 * .pi * (t * 2 + Double(i) / 6)) * 0.8
                let len = r + 2.2 + pulse
                for d in stride(from: r + 1.4, through: len, by: 0.6) {
                    img.set(Int((cx + cos(a) * d).rounded(.down)), Int((cy + sin(a) * d).rounded(.down)), sun.scaled(0.75))
                }
            }
            img.fillCircle(cx: cx, cy: cy, r: r, sun)
            img.fillCircle(cx: cx - 1, cy: cy - 1, r: r * 0.45, sun.mixed(with: .white, 0.5))
        }

        func drawShootingStar(_ img: inout PixelImage, _ f: Int) {
            let start = 12, length = 7
            guard f >= start, f < start + length else { return }
            let k = f - start
            for i in 0..<4 {
                let x = 2 + (k - i) * 2, y = 2 + (k - i)
                guard k - i >= 0 else { continue }
                img.set(x, y, RGB.white.scaled(1 - Double(i) * 0.25))
            }
        }

        // MARK: Clouds

        func cloudShape() -> [(Double, Double, Double)] {
            [(0, 0, 3.2), (4, -1.5, 3.8), (8.5, 0, 3.4), (4, 1, 3.2)]
        }

        func drawCloud(_ img: inout PixelImage, x: Double, y: Double, scale: Double, color: RGB) {
            let shade = color.scaled(0.72)
            for (dx, dy, r) in cloudShape() {
                img.fillCircle(cx: x + dx * scale, cy: y + dy * scale + 0.8, r: r * scale, shade)
            }
            for (dx, dy, r) in cloudShape() {
                img.fillCircle(cx: x + dx * scale, cy: y + dy * scale, r: r * scale, color)
            }
        }

        func drawClouds(_ img: inout PixelImage, _ t: Double) {
            let sway = sin(2 * .pi * t) * 1.2
            let sway2 = sin(2 * .pi * t + 2) * 1.0
            switch w.condition {
            case .partlyCloudy:
                drawCloud(&img, x: 16 + sway, y: 11, scale: 1, color: w.isDaylight ? RGB(225, 230, 240) : RGB(90, 95, 110))
            case .cloudy:
                drawCloud(&img, x: 2 + sway2, y: 6, scale: 0.9, color: w.isDaylight ? RGB(150, 155, 170) : RGB(60, 62, 75))
                drawCloud(&img, x: 14 + sway, y: 11, scale: 1.05, color: w.isDaylight ? RGB(205, 210, 220) : RGB(85, 88, 100))
            case .drizzle, .rain, .heavyRain, .sleet, .snow, .thunderstorm:
                let c: RGB
                switch w.condition {
                case .thunderstorm: c = RGB(70, 70, 85)
                case .snow, .sleet: c = RGB(180, 185, 200)
                default: c = RGB(115, 120, 135)
                }
                let color = w.isDaylight ? c : c.scaled(0.6)
                drawCloud(&img, x: -2 + sway2, y: 3, scale: 1, color: color.scaled(0.85))
                drawCloud(&img, x: 12 + sway, y: 3.5, scale: 1.1, color: color)
                drawCloud(&img, x: 26 + sway2, y: 3, scale: 0.95, color: color.scaled(0.9))
            default:
                break
            }
        }

        // MARK: Digits

        func drawDigits(_ img: inout PixelImage, _ f: Int, _ t: Double) {
            var flash = 0.0
            if w.condition == .thunderstorm { flash = lightningStrength(f) }
            let glintPos = (t - 0.45) * 70 // sweeps across during part of the loop
            for idx in mask {
                let x = idx % width, y = idx / width
                var c = digitColor
                // Bottom row slightly darker gives the digits some body.
                if !isDigit(x, y + 1) { c = c.scaled(0.8) }
                if w.isDaylight, [.clear, .partlyCloudy].contains(w.condition) {
                    let d = Double(x + (height - y)) - glintPos
                    if d >= 0 && d < 2.5 { c = c.mixed(with: .white, 0.85) }
                }
                if flash > 0 { c = c.mixed(with: RGB(255, 255, 210), flash) }
                img[x, y] = c
            }
            if hasCaps {
                // Snow piled on every upward-facing edge of the digits.
                for idx in mask {
                    let x = idx % width, y = idx / width
                    if !isDigit(x, y - 1) { img.set(x, y - 1, RGB(240, 245, 255)) }
                }
            } else if fahrenheit <= 20 && !stormy {
                // Frost: icy tops that sparkle.
                for (i, idx) in mask.sorted().enumerated() {
                    let x = idx % width, y = idx / width
                    if !isDigit(x, y - 1) {
                        let sparkle = (i * 7 + f / 4) % 11 == 0
                        img.set(x, y, sparkle ? .white : RGB(200, 230, 255))
                    }
                }
            }
            if fahrenheit >= 90 && w.isDaylight && !stormy {
                // Heat shimmer rising off the digits.
                for x in stride(from: 0, to: width, by: 3) {
                    guard let top = columnTop[x] else { continue }
                    let rise = (f / 2 + x * 3) % 8
                    let wobble = ((f / 3 + x) % 2 == 0) ? 0 : 1
                    img.blend(x + wobble, top - 2 - rise, RGB(255, 170, 80), alpha: 0.55 - Double(rise) * 0.06)
                }
            }
        }

        // MARK: Rain

        func drawDrop(_ img: inout PixelImage, _ p: Particle, _ f: Int) {
            let local = (f + p.phase) % p.period
            let land = landingY(p.x, capped: hasCaps)
            let y = p.startY + Double(local) * p.speed
            let color = p.dim ? RGB(70, 100, 170) : RGB(130, 175, 255)
            let fallFrames = Int(((Double(land) - p.startY) / p.speed).rounded(.up))
            if local < fallFrames {
                let yi = Int(y)
                if yi <= land {
                    img.set(p.x, yi, color)
                    if yi - 1 >= Int(p.startY) { img.set(p.x, yi - 1, color.scaled(0.55)) }
                }
            } else {
                // Splash off whatever it hit: a digit or the ground.
                let s = local - fallFrames
                let c = RGB(170, 205, 255)
                switch s {
                case 0:
                    img.set(p.x, land, c)
                    img.set(p.x - 1, land - 1, c)
                    img.set(p.x + 1, land - 1, c)
                case 1:
                    img.set(p.x - 2, land - 2, c.scaled(0.8))
                    img.set(p.x + 2, land - 2, c.scaled(0.8))
                case 2:
                    img.set(p.x - 2, land - 1, c.scaled(0.5))
                    img.set(p.x + 2, land - 1, c.scaled(0.5))
                default:
                    break
                }
            }
        }

        // MARK: Snow

        func drawFlake(_ img: inout PixelImage, _ p: Particle, _ f: Int, collide: Bool) {
            let local = (f + p.phase) % p.period
            let y = p.startY + Double(local) * p.speed
            let x = p.x + Int((sin(Double(local) / 8 + p.sway) * 1.3).rounded())
            let color = p.dim ? RGB(130, 140, 165) : RGB(245, 248, 255)
            if collide {
                let land = landingY(x, capped: hasCaps)
                if Int(y) >= land {
                    // Settled on the pile: rests there a moment, then melts in.
                    if Int(y) - land < 4 { img.set(x, land, color) }
                    return
                }
            } else if Int(y) >= height - 1 {
                return
            }
            img.set(x, Int(y), color)
        }

        // MARK: Wind

        func drawStreak(_ img: inout PixelImage, _ p: Particle, _ f: Int) {
            let local = (f + p.phase) % p.period
            let head = Int(Double(p.x + local) * p.speed) % (width + 8) - 4
            let len = p.dim ? 3 : 5
            let y = Int(p.startY)
            let color = p.dim ? RGB(140, 160, 190) : RGB(225, 235, 250)
            for i in 0..<len {
                let x = head - i
                guard x >= 0, x < width else { continue }
                var yy = y
                // Air flows over the digits instead of through them.
                if let top = columnTop[x], y >= top - 1 { yy = top - 2 }
                img.blend(x, yy, color, alpha: 1 - Double(i) / Double(len))
            }
        }

        // MARK: Fog

        func drawFog(_ img: inout PixelImage, _ t: Double) {
            let bands: [(y: Int, speed: Int, alpha: Double)] = [(8, 1, 0.35), (15, -1, 0.4), (24, 1, 0.45), (29, -1, 0.35)]
            for b in bands {
                let shift = Int(t * Double(width)) * b.speed
                for dy in 0..<3 {
                    for x in 0..<width {
                        let u = ((x + shift) % width + width) % width
                        let density = 0.5 + 0.5 * sin(Double(u) / Double(width) * 2 * .pi * 2 + Double(dy))
                        let a = b.alpha * density * (dy == 1 ? 1 : 0.6)
                        img.blend(x, b.y + dy, RGB(170, 170, 180), alpha: a)
                    }
                }
            }
        }

        // MARK: Lightning

        func lightningStrength(_ f: Int) -> Double {
            switch f {
            case 22: return 1
            case 23: return 0.7
            case 25: return 0.6
            case 26: return 0.25
            default: return 0
            }
        }

        func drawLightning(_ img: inout PixelImage, _ f: Int) {
            let s = lightningStrength(f)
            guard s > 0 else { return }
            // Strike the top of the digit nearest the middle.
            let targets = (0..<width).compactMap { x in columnTop[x].map { (x, $0) } }
            guard let target = targets.min(by: { abs($0.0 - width / 2 + 2) < abs($1.0 - width / 2 + 2) }) else { return }
            var x = target.0 + 3
            var y = 7
            let color = RGB(255, 255, 200).scaled(0.4 + 0.6 * s)
            let zig = [-1, -1, 1, -1, 0, -1, 1, -1, -1, 0, 1, 0, -1, 0]
            var i = 0
            while y < target.1 - 1 {
                img.set(x, y, color)
                y += 1
                x += zig[i % zig.count]
                x += (target.0 - x).signum() * (y > target.1 - 4 ? 1 : 0)
                i += 1
            }
            img.set(target.0, target.1 - 1, .white)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? {
        indices.contains(i) ? self[i] : nil
    }
}
