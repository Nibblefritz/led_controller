import CoreGraphics
import XCTest
@testable import PanelKit

/// Writes preview images of every scene when PREVIEW_DIR is set, so the
/// designs can be checked without a panel. CI uploads them as an artifact.
final class PreviewRenderTests: XCTestCase {
    var dir: URL?

    override func setUp() {
        if let path = ProcessInfo.processInfo.environment["PREVIEW_DIR"] {
            dir = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: dir!, withIntermediateDirectories: true)
        }
    }

    func write(_ anim: PixelAnimation, _ name: String, scale: Int = 10) throws {
        guard let dir else { return }
        if !anim.isStill {
            // A strip of sample frames, easier to review than a GIF.
            let picks = stride(from: 0, to: anim.frames.count, by: max(1, anim.frames.count / 6)).prefix(6).map { anim.frames[$0] }
            let strip = sheet(Array(picks), columns: picks.count)
            try ImageCodec.encodePNG(strip.upscaled(4)).write(to: dir.appendingPathComponent(name + "-frames.png"))
        }
        let big = anim.mapFrames { $0.upscaled(scale) }
        let data = anim.isStill ? try ImageCodec.encodePNG(big.frames[0]) : try ImageCodec.encodeGIF(big)
        try data.write(to: dir.appendingPathComponent(name + (anim.isStill ? ".png" : ".gif")))
    }

    /// A sheet of stills laid out in a grid, 32×32 each with a gap.
    func sheet(_ tiles: [PixelImage], columns: Int) -> PixelImage {
        let rows = (tiles.count + columns - 1) / columns
        var out = PixelImage(width: columns * 34, height: rows * 34, fill: RGB(40, 40, 40))
        for (i, t) in tiles.enumerated() {
            out.draw(t, x: (i % columns) * 34 + 1, y: (i / columns) * 34 + 1)
        }
        return out
    }

    func testRenderWeatherPreviews() throws {
        guard dir != nil else { throw XCTSkip("PREVIEW_DIR not set") }
        var stills: [PixelImage] = []
        for day in [true, false] {
            for c in SkyCondition.allCases {
                let temp: Double = c == .snow || c == .sleet ? -4 : (c == .clear && day ? 35 : 18)
                let a = WeatherScene.render(WeatherSnapshot(condition: c, temperatureC: temp, isDaylight: day), unit: .fahrenheit)
                try write(a, "weather-\(c.rawValue)-\(day ? "day" : "night")")
                stills.append(a.frames[23])
            }
        }
        try write(PixelAnimation(still: sheet(stills, columns: 11)), "weather-sheet", scale: 6)
        // Cold-but-clear frost and the temperature colour ramp.
        var ramp: [PixelImage] = []
        for f in stride(from: -10.0, through: 105, by: 10) {
            ramp.append(WeatherScene.render(WeatherSnapshot(condition: .clear, temperatureC: (f - 32) * 5 / 9, isDaylight: true), unit: .fahrenheit).frames[10])
        }
        try write(PixelAnimation(still: sheet(ramp, columns: 6)), "weather-temperature-ramp", scale: 6)
    }

    func testRenderSportsPreviews() throws {
        guard dir != nil else { throw XCTSkip("PREVIEW_DIR not set") }
        let uta = Team(league: .nhl, espnID: "1", abbreviation: "UTA", name: "Utah Mammoth", color: "6CACE4", alternateColor: "010101")
        let col = Team(league: .nhl, espnID: "2", abbreviation: "COL", name: "Colorado Avalanche", color: "6F263D", alternateColor: "236192")
        let sf = Team(league: .nfl, espnID: "25", abbreviation: "SF", name: "San Francisco 49ers", color: "AA0000", alternateColor: "B3995D")
        let dal = Team(league: .nfl, espnID: "6", abbreviation: "DAL", name: "Dallas Cowboys", color: "002A5C", alternateColor: "B0B7BC")
        let utah = Team(league: .ncaaf, espnID: "254", abbreviation: "UTAH", name: "Utah Utes", color: "CC0000", alternateColor: "FFFFFF")
        let byu = Team(league: .ncaaf, espnID: "252", abbreviation: "BYU", name: "BYU Cougars", color: "002E5D", alternateColor: "FFFFFF")
        let sea = Team(league: .nfl, espnID: "26", abbreviation: "SEA", name: "Seattle Seahawks", color: "002A5C", alternateColor: "69BE28")

        func g(_ a: Team, _ h: Team, _ s: GameState, _ sc: (Int, Int)?, period: Int = 2, clock: String = "8:15", date: Date = Date()) -> Game {
            Game(league: h.league, eventID: a.abbreviation + h.abbreviation, name: "", date: date, state: s, period: period, clock: clock,
                 home: Competitor(team: h, score: sc?.1, isHome: true), away: Competitor(team: a, score: sc?.0, isHome: false))
        }
        let logo = { (t: Team) in HandDrawnLogos.logo(for: t) ?? LogoStore.fallback(for: t) }
        let live = g(col, uta, .live, (2, 3))
        try write(ScoreboardRenderer.single(live, awayLogo: logo(col), homeLogo: logo(uta)), "game-live-nhl")
        let fin = g(dal, sf, .final, (17, 27), period: 4)
        try write(ScoreboardRenderer.single(fin, awayLogo: logo(dal), homeLogo: logo(sf)), "game-final-nfl")
        let pre = g(byu, utah, .pre, nil, date: Date().addingTimeInterval(3600 * 3))
        try write(ScoreboardRenderer.single(pre, awayLogo: logo(byu), homeLogo: logo(utah)), "game-pregame-ncaaf")
        let multi = ScoreboardRenderer.multi([live, fin, pre, g(sea, sf, .live, (7, 14))])
        try write(multi, "multi-score")
        try write(ScoreboardRenderer.celebration(team: uta, logo: logo(uta), kind: .goal), "celebrate-goal")
        try write(ScoreboardRenderer.celebration(team: sf, logo: logo(sf), kind: .touchdown), "celebrate-td")
        try write(ScoreboardRenderer.goalLamp(team: uta), "goal-lamp-uta")
        try write(ScoreboardRenderer.goalLamp(team: col), "goal-lamp-col")
        try write(ScoreboardRenderer.goalLamp(team: Team(league: .nhl, espnID: "17", abbreviation: "DET", name: "Detroit Red Wings", color: "CE1126", alternateColor: "FFFFFF")), "goal-lamp-det")
        try write(PixelAnimation(still: logo(uta)), "logo-mammoth", scale: 16)
        try write(ScoreboardRenderer.single(g(sea, dal, .live, (0, 3)), awayLogo: LogoStore.fallback(for: sea), homeLogo: logo(dal)), "game-fallback-logo")
    }

    func testRenderConversionPreviews() throws {
        guard dir != nil else { throw XCTSkip("PREVIEW_DIR not set") }
        // A synthetic "photo": sky gradient, sun, hills, at 600×400.
        let w = 600, h = 400
        var src = PixelImage(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                var c = RGB(70, 130, 200).mixed(with: RGB(250, 200, 150), Double(y) / Double(h))
                let hill = 260 + Int(40 * sin(Double(x) / 70))
                if y > hill { c = RGB(40, 120, 50).mixed(with: RGB(20, 60, 25), Double(y - hill) / 140) }
                let dx = Double(x - 430), dy = Double(y - 120)
                if dx * dx + dy * dy < 55 * 55 { c = RGB(255, 220, 60) }
                src[x, y] = c
            }
        }
        let cg = ImageCodec.cgImage(src)!
        let media = SourceMedia(frames: [cg], delays: [100])
        var tiles: [PixelImage] = []
        for s in [0.0, 0.5, 1.0] {
            tiles.append(ImageConverter.convert(media, settings: ConversionSettings(mode: .pixelArt, pixelStrength: s)).frames[0])
        }
        tiles.append(ImageConverter.convert(media, settings: ConversionSettings(mode: .shrinkToFit)).frames[0])
        tiles.append(ImageConverter.convert(media, settings: ConversionSettings(mode: .shrinkToFit, crop: CropSpec(zoom: 2, centerX: 0.72, centerY: 0.3))).frames[0])
        try write(PixelAnimation(still: sheet(tiles, columns: 5)), "conversion-sheet", scale: 8)

        // Contrast slider: off, half, full, for both modes.
        var contrast: [PixelImage] = []
        for mode in ConversionMode.allCases {
            for amount in [0.0, 0.5, 1.0] {
                contrast.append(ImageConverter.convert(media, settings: ConversionSettings(mode: mode, separation: amount)).frames[0])
            }
        }
        try write(PixelAnimation(still: sheet(contrast, columns: 3)), "contrast-sheet", scale: 8)

        // Shadows and highlights: each slider at -1 and 1, pixel-art mode.
        let tones: [(Double, Double)] = [(0, 0), (-1, 0), (1, 0), (0, -1), (0, 1)]
        let toneTiles = tones.map { ImageConverter.convert(media, settings: ConversionSettings(mode: .shrinkToFit, shadows: $0.0, highlights: $0.1)).frames[0] }
        try write(PixelAnimation(still: sheet(toneTiles, columns: 5)), "shadows-highlights-sheet", scale: 8)
    }

    func testRenderUsagePreview() throws {
        guard dir != nil else { throw XCTSkip("PREVIEW_DIR not set") }
        let now = Date()
        let sections = [
            UsageSection(tool: .claude, meters: [
                UsageMeter(label: "5H", used: 0.42, resetsAt: now.addingTimeInterval(2 * 3600 + 900)),
                UsageMeter(label: "WK", used: 0.88, resetsAt: now.addingTimeInterval(3 * 86400)),
            ]),
            UsageSection(tool: .gemini, meters: [
                UsageMeter(label: "5H", used: 0.1, resetsAt: now.addingTimeInterval(1500)),
                UsageMeter(label: "WK", used: 0.6),
            ]),
        ]
        let a = UsageRenderer.render(sections, now: now)
        let missing = UsageRenderer.render([], tool: .gemini).frames
        try write(PixelAnimation(still: sheet(a.frames + missing, columns: 4)), "usage-sheet", scale: 8)
    }

    func testRenderNewYearPreview() throws {
        let times: [Double] = [3 * 86400 + 7 * 3600 + 754, 4 * 3600 + 62, 1799, 30, 10.4, 10, 8.6, 5.4, 2.8, 0.2, -1.6, -5]
        let tiles = times.map { NewYearRenderer.frame(remaining: $0, year: 2027) }
        try write(PixelAnimation(still: sheet(tiles, columns: 6)), "new-year-sheet", scale: 6)
        // The biggest clip has to upload in the minute before midnight.
        let target = NewYearCountdown.target(at: Date())
        let finale = NewYearRenderer.clip(NewYearClip(start: target.addingTimeInterval(-75), target: target))
        let bytes = try ImageCodec.encodeGIF(finale.mergingDuplicateFrames()).count
        print("New Year's finale clip: \(bytes / 1024) KB")
        XCTAssertLessThan(bytes, 200 * 1024)
    }

    func testRenderLogoSheet() throws {
        guard dir != nil else { throw XCTSkip("PREVIEW_DIR not set") }
        var tiles: [PixelImage] = []
        for key in HandDrawnLogos.drawnKeys {
            var t = PixelImage(width: 32, height: 32)
            t.draw(HandDrawnLogos.image(HandDrawnLogos.grids[key]!), x: 9, y: 2)
            t.text(String(key.split(separator: ":")[1]), centerX: 16, y: 22, font: .small, color: .white)
            tiles.append(t)
        }
        try write(PixelAnimation(still: sheet(tiles, columns: 5)), "logo-sheet", scale: 8)
    }
}
