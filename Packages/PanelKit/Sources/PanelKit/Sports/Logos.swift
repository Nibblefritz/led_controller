import CoreGraphics
import Foundation

/// Team logos at panel size. Kyle's teams and their rivals are drawn by
/// hand; every other team's ESPN logo is shrunk automatically.
public actor LogoStore {
    public static let size = 13

    private var memory: [String: PixelImage] = [:]
    private let session: URLSession
    private let cacheDir: URL

    public init(session: URLSession = .shared) {
        self.session = session
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDir = caches.appendingPathComponent("TeamLogos", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public func logo(for team: Team) async -> PixelImage {
        if let hand = HandDrawnLogos.logo(for: team) { return hand }
        if let hit = memory[team.id] { return hit }
        let file = cacheDir.appendingPathComponent("\(team.league.rawValue)-\(team.espnID).png")
        var data = try? Data(contentsOf: file)
        if data == nil, let url = team.logoURL {
            data = try? await session.data(from: url).0
            if let d = data { try? d.write(to: file) }
        }
        let img = data.flatMap { try? ImageCodec.decode($0).frames.first }.map { Self.pixelate($0, team: team) }
            ?? Self.fallback(for: team)
        memory[team.id] = img
        return img
    }

    /// Shrinks a logo, puts transparency on black, and lifts colours that
    /// would vanish on LEDs (black outlines become dim grey).
    public static func pixelate(_ image: CGImage, team: Team) -> PixelImage {
        let (rgb, alpha) = Resampler.renderWithAlpha(image, width: size, height: size)
        var out = PixelImage(width: size, height: size)
        for i in 0..<(size * size) where alpha[i] > 90 {
            var c = rgb.pixels[i]
            if c.maxChannel < 50 { c = RGB(45, 45, 55) }
            out.pixels[i] = c
        }
        let palette = Quantizer.palette(from: out.pixels, colors: 8)
        return Quantizer.apply(palette, to: out)
    }

    /// A plain disc with the abbreviation, when no logo is available.
    public static func fallback(for team: Team) -> PixelImage {
        var img = PixelImage(width: size, height: size)
        img.fillCircle(cx: 6.5, cy: 6.5, r: 6.4, team.displayColor.scaled(0.55))
        let abbr = String(team.abbreviation.prefix(3))
        img.text(abbr, centerX: 7, y: 4, font: .small, color: .white)
        return img
    }
}

public enum HandDrawnLogos {
    /// Keys are "league:ABBR". Several abbreviations are listed where ESPN
    /// has used more than one for a team.
    public static func logo(for team: Team) -> PixelImage? {
        let key = "\(team.league.rawValue):\(team.abbreviation.uppercased())"
        if let grid = grids[key] { return image(grid) }
        // The Mammoth have had more than one abbreviation since moving to Utah.
        if team.league == .nhl, team.name.localizedCaseInsensitiveContains("Mammoth") || team.name.localizedCaseInsensitiveContains("Utah") {
            return image(grids["nhl:UTA"]!)
        }
        return nil
    }

    public static var drawnKeys: [String] { grids.keys.sorted() }

    static func image(_ g: Grid) -> PixelImage {
        var img = PixelImage(width: LogoStore.size, height: LogoStore.size)
        for (y, row) in g.rows.enumerated() {
            for (x, ch) in row.enumerated() {
                if let c = g.palette[ch] { img.set(x, y, c) }
            }
        }
        return img
    }

    struct Grid {
        var palette: [Character: RGB]
        var rows: [String]
    }

    static let grids: [String: Grid] = {
        var g: [String: Grid] = [:]

        // Utah Mammoth: side-on head facing right, a snowy peak for a crown,
        // black body in a mountain-blue outline, white tusk curling under.
        // Black would be off on the LEDs, so the body is a very dark navy.
        let mammoth = Grid(palette: ["b": RGB(110, 175, 230), "k": RGB(22, 26, 40), "w": RGB(245, 245, 245)], rows: [
            ".......b.....",
            "......bwb....",
            "....bbwwwb...",
            "..bbwwwkwwb..",
            "bbwwwkkkwwwb.",
            "bwwkkkkkkkwb.",
            ".bkkkkkbkkkb.",
            ".bkkkkkkkbkb.",
            "..bkkkkkkbkb.",
            "...bkkkkbbkb.",
            "....bwbb.bkbw",
            ".....bww.bkbw",
            ".......wwwww.",
        ])
        g["nhl:UTA"] = mammoth
        g["nhl:UTAH"] = mammoth
        g["nhl:UTM"] = mammoth

        // Colorado Avalanche: burgundy A over a blue swoosh.
        let avs = Grid(palette: ["m": RGB(170, 40, 85), "b": RGB(60, 130, 215)], rows: [
            "......m......",
            ".....mmm.....",
            ".....mmm.....",
            "....mm.mm....",
            "....mm.mm....",
            "...mm...mm...",
            "...mmmmmmm...",
            "..mm.....mm..",
            "..mm.....mm..",
            ".mm.......mm.",
            "bbbbbbbbbbbbb",
            ".bbbbbbbbbbb.",
            ".............",
        ])
        g["nhl:COL"] = avs

        // Vegas Golden Knights: gold helmet shield.
        let vgk = Grid(palette: ["g": RGB(200, 165, 90), "s": RGB(150, 150, 160), "r": RGB(200, 20, 40)], rows: [
            "...ggggggg...",
            "..gsssssssg..",
            ".gsssssssssg.",
            ".gsrrrrrrrsg.",
            ".gssss.ssssg.",
            ".gsss...sssg.",
            ".gsss...sssg.",
            ".gssss.ssssg.",
            "..gsssssssg..",
            "..gsssssssg..",
            "...gsssssg...",
            "....gsssg....",
            ".....ggg.....",
        ])
        g["nhl:VGK"] = vgk

        // Utah Utes: red block U on a white disc, two feathers hanging on the
        // left. The logo's black ring is the unlit gap around the disc.
        let utes = Grid(palette: ["r": RGB(215, 25, 40), "w": RGB(240, 240, 240), "g": RGB(120, 120, 130)], rows: [
            ".....wwwwww..",
            "..w.wwwwwwww.",
            ".w.wrrrwwrrrw",
            "ww.wwrrwwrrww",
            "wg.wwrrwwrrww",
            "ww.wwrrwwrrww",
            "gw.wwrrwwrrww",
            "ww..wrrrrrrw.",
            "wgw.wwrrrrww.",
            "ww.w.wwwwww..",
            "gw.wg........",
            ".w.ww........",
            "....w........",
        ])
        g["ncaaf:UTAH"] = utes
        g["ncaaf:UTA"] = utes

        // BYU: white Y on a royal blue oval.
        let byu = Grid(palette: ["b": RGB(20, 70, 200), "w": RGB(240, 240, 240)], rows: [
            ".............",
            "...bbbbbbb...",
            ".bbbbbbbbbbb.",
            "bbwwbbbbbwwbb",
            "bbbwwbbbwwbbb",
            "bbbbwwbwwbbbb",
            "bbbbbwwwbbbbb",
            "bbbbbbwbbbbbb",
            "bbbbbbwbbbbbb",
            "bbbbbwwwbbbbb",
            ".bbbbbbbbbbb.",
            "...bbbbbbb...",
            ".............",
        ])
        g["ncaaf:BYU"] = byu

        // San Francisco 49ers: red oval, gold rim, white SF.
        let sf = Grid(palette: ["r": RGB(210, 20, 40), "g": RGB(200, 165, 90), "w": RGB(245, 245, 245)], rows: [
            ".............",
            "...ggggggg...",
            ".ggrrrrrrrgg.",
            "grrrrrrrrrrrg",
            "grrrwwrwwwrrg",
            "grrwrrrwrrrrg",
            "grrrwrrwwrrrg",
            "grrrrwrwrrrrg",
            "grrwwrrwrrrrg",
            "grrrrrrrrrrrg",
            ".ggrrrrrrrgg.",
            "...ggggggg...",
            ".............",
        ])
        g["nfl:SF"] = sf

        // Dallas Cowboys: blue star, white outline.
        let dal = Grid(palette: ["b": RGB(30, 80, 220), "w": RGB(235, 235, 240)], rows: [
            "......w......",
            ".....wbw.....",
            ".....wbw.....",
            "....wbbbw....",
            "wwwwwbbbwwwww",
            ".wbbbbbbbbbw.",
            "..wbbbbbbbw..",
            "...wbbbbbw...",
            "...wbbbbbw...",
            "..wbbbwbbbw..",
            "..wbbw.wbbw..",
            ".wbw.....wbw.",
            ".ww.......ww.",
        ])
        g["nfl:DAL"] = dal

        return g
    }()
}
