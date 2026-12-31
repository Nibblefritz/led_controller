import Foundation

public enum League: String, Codable, CaseIterable, Identifiable, Sendable {
    case nhl, nfl, ncaaf

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nhl: return "NHL"
        case .nfl: return "NFL"
        case .ncaaf: return "College Football"
        }
    }

    var espnPath: String {
        switch self {
        case .nhl: return "hockey/nhl"
        case .nfl: return "football/nfl"
        case .ncaaf: return "football/college-football"
        }
    }

    var regulationPeriods: Int { self == .nhl ? 3 : 4 }
}

public struct Team: Codable, Hashable, Identifiable, Sendable {
    public var league: League
    /// ESPN's team id.
    public var espnID: String
    public var abbreviation: String
    public var name: String
    public var color: String?
    public var alternateColor: String?
    public var logoURL: URL?

    public var id: String { "\(league.rawValue):\(espnID)" }

    public init(league: League, espnID: String, abbreviation: String, name: String, color: String? = nil, alternateColor: String? = nil, logoURL: URL? = nil) {
        self.league = league
        self.espnID = espnID
        self.abbreviation = abbreviation
        self.name = name
        self.color = color
        self.alternateColor = alternateColor
        self.logoURL = logoURL
    }

    /// The team colour that will actually show up on the LEDs: the primary
    /// colour unless it is too dark, then the alternate, brightened if needed.
    public var displayColor: RGB {
        let primary = color.flatMap(RGB.init(hex:))
        let alternate = alternateColor.flatMap(RGB.init(hex:))
        if let p = primary, p.maxChannel >= 100, !p.isGrayish { return p.ledVisible() }
        if let a = alternate, a.maxChannel >= 90 { return a.ledVisible() }
        return (primary ?? alternate ?? .white).ledVisible()
    }
}

extension Team {
    /// The colour a goal lamp spins in: the team's primary colour, unless it
    /// is red or white (or too grey to show), then the next usable colour in
    /// their palette. Teams with nothing but red, white and black get the
    /// hue next to red on the spectrum, a hot orange.
    public var goalLampColor: RGB {
        let palette = [color, alternateColor].compactMap { $0.flatMap(RGB.init(hex:)) }
        if let c = palette.first(where: { $0.isLampFriendly }) { return c.lampBright }
        return RGB(255, 105, 0)
    }
}

extension RGB {
    /// Hue in degrees, saturation and value from 0 to 1.
    var hsv: (h: Double, s: Double, v: Double) {
        let r = Double(r) / 255, g = Double(g) / 255, b = Double(b) / 255
        let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
        var h = 0.0
        if d > 0 {
            if hi == r { h = 60 * (g - b) / d } else if hi == g { h = 60 * ((b - r) / d + 2) } else { h = 60 * ((r - g) / d + 4) }
            if h < 0 { h += 360 }
        }
        return (h, hi == 0 ? 0 : d / hi, hi)
    }

    init(hue: Double, saturation s: Double, value v: Double) {
        let c = v * s, hp = hue.truncatingRemainder(dividingBy: 360) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch hp {
        case ..<1: (r, g, b) = (c, x, 0)
        case ..<2: (r, g, b) = (x, c, 0)
        case ..<3: (r, g, b) = (0, c, x)
        case ..<4: (r, g, b) = (0, x, c)
        case ..<5: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        let m = v - c
        self.init(r: Int(((r + m) * 255).rounded()), g: Int(((g + m) * 255).rounded()), b: Int(((b + m) * 255).rounded()))
    }

    /// Not white, grey, black or red.
    var isLampFriendly: Bool {
        let (h, s, v) = hsv
        if s < 0.3 || v < 0.1 { return false }
        return !(h < 15 || h >= 345)
    }

    /// Full brightness with the hue kept, so even navy glows like a lamp.
    var lampBright: RGB {
        let (h, s, _) = hsv
        return RGB(hue: h, saturation: max(0.55, s), value: 1)
    }

    var isGrayish: Bool {
        let lo = min(r, g, b)
        return Int(maxChannel) - Int(lo) < 20 && maxChannel < 140
    }
}

public enum GameState: String, Codable, Sendable {
    case pre, live, final
}

public struct Competitor: Codable, Hashable, Sendable {
    public var team: Team
    public var score: Int?
    public var isHome: Bool
    public var rank: Int?

    public init(team: Team, score: Int?, isHome: Bool, rank: Int? = nil) {
        self.team = team
        self.score = score
        self.isHome = isHome
        self.rank = rank
    }
}

public struct Game: Codable, Hashable, Identifiable, Sendable {
    public var league: League
    public var eventID: String
    public var name: String
    public var date: Date
    public var state: GameState
    /// ESPN status name, e.g. STATUS_HALFTIME or STATUS_END_PERIOD.
    public var statusName: String
    public var period: Int
    public var clock: String
    public var home: Competitor
    public var away: Competitor

    public var id: String { "\(league.rawValue):\(eventID)" }

    public init(league: League, eventID: String, name: String, date: Date, state: GameState, statusName: String = "", period: Int = 0, clock: String = "", home: Competitor, away: Competitor) {
        self.league = league
        self.eventID = eventID
        self.name = name
        self.date = date
        self.state = state
        self.statusName = statusName
        self.period = period
        self.clock = clock
        self.home = home
        self.away = away
    }

    public func involves(_ team: Team) -> Bool {
        home.team.league == team.league && (home.team.espnID == team.espnID || away.team.espnID == team.espnID)
    }

    /// Up to 8 characters for the bottom line of the panel.
    public func statusLine(now: Date = Date(), calendar: Calendar = .current) -> String {
        switch state {
        case .final:
            return period > league.regulationPeriods ? (league == .nhl && period >= 5 ? "FINAL SO" : "FINAL OT") : "FINAL"
        case .pre:
            if statusName.contains("POSTPONED") { return "PPD" }
            if statusName.contains("CANCELED") { return "CANCELED" }
            if statusName.contains("DELAYED") { return "DELAYED" }
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: "en_US_POSIX")
            f.amSymbol = "A"
            f.pmSymbol = "P"
            if calendar.isDate(date, inSameDayAs: now) {
                f.dateFormat = calendar.component(.minute, from: date) == 0 ? "ha" : "h:mma"
            } else {
                f.dateFormat = calendar.component(.minute, from: date) == 0 ? "EEE ha" : "EEE h:mm"
            }
            return f.string(from: date).uppercased()
        case .live:
            if statusName.contains("HALFTIME") { return "HALF" }
            let p = periodName
            if statusName.contains("END_PERIOD") || statusName.contains("END_OF_PERIOD") { return "END \(p)" }
            if league == .nhl && period >= 5 { return "SHOOTOUT" }
            return clock.isEmpty ? p : "\(p) \(clock)"
        }
    }

    var periodName: String {
        if period > league.regulationPeriods {
            let ot = period - league.regulationPeriods
            return ot == 1 ? "OT" : "\(ot)OT"
        }
        return league == .nhl ? "P\(period)" : "Q\(period)"
    }
}
