import Foundation

public enum ScoreboardRenderer {
    static let dim = RGB(170, 170, 175)

    /// One game: both logos on top, big scores in team colours, status line
    /// at the bottom. Live games blink a small red dot.
    public static func single(_ game: Game, awayLogo: PixelImage, homeLogo: PixelImage, now: Date = Date()) -> PixelAnimation {
        var base = PixelImage()
        base.draw(awayLogo, x: 1, y: 1, transparent: .black)
        base.draw(homeLogo, x: 18, y: 1, transparent: .black)

        let away = game.away, home = game.home
        if game.state == .pre {
            base.text(String(away.team.abbreviation.prefix(4)), centerX: 7, y: 17, font: .small, color: away.team.displayColor)
            base.text(String(home.team.abbreviation.prefix(4)), centerX: 25, y: 17, font: .small, color: home.team.displayColor)
        } else {
            let a = away.score ?? 0, h = home.score ?? 0
            var ac = away.team.displayColor, hc = home.team.displayColor
            if game.state == .final {
                if a < h { ac = ac.scaled(0.45) }
                if h < a { hc = hc.scaled(0.45) }
            }
            base.text(String(a), centerX: 8, y: 16, font: .large, color: ac)
            base.text(String(h), centerX: 25, y: 16, font: .large, color: hc)
        }
        base.text(game.statusLine(now: now), centerX: 16, y: 26, font: .small, color: dim)

        guard game.state == .live else { return PixelAnimation(still: base) }
        var on = base
        on.fillRect(x: 15, y: 6, w: 2, h: 2, RGB(230, 20, 20))
        return PixelAnimation(frames: [on, base], delays: [700, 500])
    }

    /// Up to four games in 16×16 quadrants: away and home abbreviations in
    /// team colours, scores below. Pages of four rotate every `pageSeconds`.
    public static func multi(_ games: [Game], pageSeconds: Int = 8, now: Date = Date()) -> PixelAnimation {
        guard !games.isEmpty else {
            var img = PixelImage()
            img.text("NO", centerX: 16, y: 9, font: .small, color: dim)
            img.text("GAMES", centerX: 16, y: 16, font: .small, color: dim)
            return PixelAnimation(still: img)
        }
        var pages: [PixelImage] = []
        for start in stride(from: 0, to: games.count, by: 4) {
            var page = PixelImage()
            // A faint checkerboard keeps neighbouring games apart.
            page.fillRect(x: 16, y: 0, w: 16, h: 16, RGB(22, 22, 34))
            page.fillRect(x: 0, y: 16, w: 16, h: 16, RGB(22, 22, 34))
            for (i, g) in games[start..<min(start + 4, games.count)].enumerated() {
                drawQuadrant(&page, g, x: (i % 2) * 16, y: (i / 2) * 16, now: now)
            }
            pages.append(page)
        }
        return PixelAnimation(frames: pages, delays: Array(repeating: pageSeconds * 1000, count: pages.count))
    }

    static func drawQuadrant(_ img: inout PixelImage, _ g: Game, x: Int, y: Int, now: Date) {
        let a = String(g.away.team.abbreviation.prefix(4))
        let h = String(g.home.team.abbreviation.prefix(4))
        img.text(a, x: x + (a.count >= 4 ? 0 : 1), y: y, font: .small, color: g.away.team.displayColor)
        img.text(h, x: x + (h.count >= 4 ? 0 : 1), y: y + 5, font: .small, color: g.home.team.displayColor)
        switch g.state {
        case .pre:
            var t = g.statusLine(now: now)
            if t.hasSuffix("P") || t.hasSuffix("A") { t.removeLast() } // "7:30P" -> "7:30" to fit
            if t.count > 4, let space = t.lastIndex(of: " ") { t = String(t[t.index(after: space)...]) }
            img.text(String(t.prefix(5)), centerX: x + 8, y: y + 10, font: .small, color: RGB(120, 120, 125))
        case .live, .final:
            let as_ = g.away.score ?? 0, hs = g.home.score ?? 0
            var ac = RGB.white, hc = RGB.white
            if g.state == .final {
                ac = as_ >= hs ? RGB(200, 200, 200) : RGB(90, 90, 90)
                hc = hs >= as_ ? RGB(200, 200, 200) : RGB(90, 90, 90)
            }
            img.text(String(as_), x: x, y: y + 10, font: .small, color: ac)
            let hsText = String(hs)
            img.text(hsText, x: x + 16 - PixelFont.small.width(of: hsText), y: y + 10, font: .small, color: hc)
            if g.state == .live { img.set(x + 15, y, RGB(40, 220, 60)) }
        }
    }

    /// Orders games for the multi-score view: followed teams first, then
    /// live, then upcoming, then finished; capped at `limit`.
    public static func multiScoreOrder(_ games: [Game], followed: [Team], limit: Int = 16) -> [Game] {
        func rank(_ g: Game) -> Int {
            if followed.contains(where: { g.involves($0) }) { return 0 }
            switch g.state {
            case .live: return 1
            case .pre: return 2
            case .final: return 3
            }
        }
        return Array(games.sorted { (rank($0), $0.date) < (rank($1), $1.date) }.prefix(limit))
    }

    // MARK: Celebrations

    public enum ScoreKind {
        case goal, touchdown, fieldGoal, safety, score

        public static func from(league: League, points: Int) -> ScoreKind {
            if league == .nhl { return .goal }
            switch points {
            case 6, 7, 8: return .touchdown
            case 3: return .fieldGoal
            case 2: return .safety
            default: return .score
            }
        }

        var text: String {
            switch self {
            case .goal: return "GOAL!"
            case .touchdown: return "TD!"
            case .fieldGoal: return "FG"
            case .safety: return "SAFE"
            case .score: return "SCORE"
            }
        }
    }

    /// A few seconds of flashing team colours, confetti and a banner when a
    /// followed team scores.
    public static func celebration(team: Team, logo: PixelImage, kind: ScoreKind) -> PixelAnimation {
        let primary = team.displayColor
        let alt = team.alternateColor.flatMap(RGB.init(hex:))?.ledVisible() ?? .white
        var rng = SeededRandom(seed: 42)
        let confetti = (0..<24).map { _ in (rng.int(0..<32), rng.int(0..<32), rng.int(1..<3)) }
        var frames: [PixelImage] = []
        for f in 0..<24 {
            var img = PixelImage()
            if f % 6 < 2 { img.fill(primary.scaled(0.25)) }
            for (i, c) in confetti.enumerated() {
                let y = (c.1 + f * c.2) % 32
                img.set(c.0, y, i % 2 == 0 ? primary : alt)
            }
            img.draw(logo, x: 10, y: 1, transparent: .black)
            let color = f % 4 < 2 ? primary : alt
            let font: PixelFont = kind == .score ? .small : .large
            img.text(kind.text, centerX: 16, y: 19, font: font, color: color)
            frames.append(img)
        }
        return PixelAnimation(frames: frames, delays: Array(repeating: 125, count: frames.count))
    }

    /// How long a goal lamp stays up before the game comes back.
    public static let goalLampSeconds: TimeInterval = 9

    /// A spinning goal lamp in the scoring team's lamp colour: a glass dome
    /// on its housing, beams sweeping the dark, and a flashing GOAL. One
    /// revolution; the panel loops it.
    public static func goalLamp(team: Team) -> PixelAnimation {
        let lamp = team.goalLampColor
        let frameCount = 16
        let (cx, cy) = (16.0, 22.0) // the bulb, where the beams start
        var frames: [PixelImage] = []
        for f in 0..<frameCount {
            let theta = Double(f) / Double(frameCount) * 2 * .pi
            let facing = cos(theta) // 1 when the reflector points at us
            var img = PixelImage(fill: lamp.scaled(0.05 + 0.2 * max(0, facing)))

            // Two opposite beams turning around the bulb, upper half only.
            for y in 0..<Int(cy) {
                for x in 0..<32 {
                    let dx = Double(x) - cx, dy = Double(y) - cy
                    let a = atan2(-dy, dx) // 0 = right, pi/2 = straight up
                    var best = 0.0
                    for beam in [theta, theta + .pi] {
                        var d = abs(remainder(a - beam, 2 * .pi))
                        d = min(d, 2 * .pi - d)
                        best = max(best, 1 - d / 0.38)
                    }
                    guard best > 0 else { continue }
                    let dist = (dx * dx + dy * dy).squareRoot()
                    img.blend(x, y, lamp, alpha: min(1, best * 0.95 * (1.25 - dist / 28)))
                }
            }

            // Housing.
            img.fillRect(x: 9, y: 27, w: 14, h: 4, RGB(55, 55, 65))
            img.fillRect(x: 9, y: 26, w: 14, h: 1, RGB(100, 100, 112))
            img.fillRect(x: 11, y: 31, w: 10, h: 1, RGB(35, 35, 42))

            // Dome, with the reflector's hot spot sliding across it.
            let spot = cx + 5 * sin(theta)
            for y in 17...25 {
                for x in 9...22 {
                    let nx = (Double(x) + 0.5 - cx) / 6.6, ny = (Double(y) + 0.5 - 26) / 9
                    guard nx * nx + ny * ny <= 1 else { continue }
                    let near = max(0, 1 - abs(Double(x) + 0.5 - spot) / 3.5) * (0.35 + 0.65 * max(0, facing))
                    var c = lamp.scaled(0.62 + 0.38 * near)
                    if near > 0.6 { c = c.mixed(with: .white, (near - 0.6) * 1.6) }
                    img.set(x, y, c)
                }
            }
            img.set(13, 19, lamp.mixed(with: .white, 0.7)) // glint on the glass

            let word = f % 8 < 4 ? lamp : RGB.white
            img.text("GOAL", centerX: 16, y: 2, font: .large, color: word)
            frames.append(img)
        }
        return PixelAnimation(frames: frames, delays: Array(repeating: 70, count: frameCount))
    }
}
