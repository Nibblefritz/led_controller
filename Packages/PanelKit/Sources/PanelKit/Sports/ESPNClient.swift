import Foundation

/// Reads ESPN's public scoreboard and team feeds. These are unofficial and
/// need no key; parsing is lenient so a missing field skips a game rather
/// than failing the whole board.
public struct ESPNClient: Sendable {
    public var session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    static let base = "https://site.api.espn.com/apis/site/v2/sports/"

    /// The league's current board: today for the NHL, the current week for football.
    public func scoreboard(_ league: League, date: Date? = nil) async throws -> [Game] {
        var c = URLComponents(string: Self.base + league.espnPath + "/scoreboard")!
        var q: [URLQueryItem] = [.init(name: "limit", value: "300")]
        if league == .ncaaf { q.append(.init(name: "groups", value: "80")) } // all FBS games
        let day = date ?? (league == .nhl ? Date() : nil)
        if let day {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd"
            f.locale = Locale(identifier: "en_US_POSIX")
            q.append(.init(name: "dates", value: f.string(from: day)))
        }
        c.queryItems = q
        let (data, _) = try await session.data(from: c.url!)
        return try Self.parseScoreboard(data, league: league)
    }

    public func teams(_ league: League) async throws -> [Team] {
        var c = URLComponents(string: Self.base + league.espnPath + "/teams")!
        var q: [URLQueryItem] = [.init(name: "limit", value: "1000")]
        if league == .ncaaf { q.append(.init(name: "groups", value: "80")) }
        c.queryItems = q
        let (data, _) = try await session.data(from: c.url!)
        return try Self.parseTeams(data, league: league)
    }

    // MARK: Parsing

    static func parseDate(_ s: String) -> Date? {
        for format in ["yyyy-MM-dd'T'HH:mm'Z'", "yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return ISO8601DateFormatter().date(from: s)
    }

    static func team(from j: [String: Any], league: League) -> Team? {
        guard let id = j["id"] as? String else { return nil }
        let abbr = (j["abbreviation"] as? String) ?? (j["shortDisplayName"] as? String) ?? "?"
        var logo = (j["logo"] as? String).flatMap(URL.init(string:))
        if logo == nil, let logos = j["logos"] as? [[String: Any]], let href = logos.first?["href"] as? String {
            logo = URL(string: href)
        }
        return Team(
            league: league,
            espnID: id,
            abbreviation: abbr.uppercased(),
            name: (j["displayName"] as? String) ?? abbr,
            color: j["color"] as? String,
            alternateColor: j["alternateColor"] as? String,
            logoURL: logo
        )
    }

    public static func parseScoreboard(_ data: Data, league: League) throws -> [Game] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let events = root["events"] as? [[String: Any]] ?? []
        return events.compactMap { e -> Game? in
            guard let id = e["id"] as? String,
                  let comp = (e["competitions"] as? [[String: Any]])?.first,
                  let competitors = comp["competitors"] as? [[String: Any]], competitors.count == 2 else { return nil }
            let status = (e["status"] as? [String: Any]) ?? (comp["status"] as? [String: Any]) ?? [:]
            let type = status["type"] as? [String: Any] ?? [:]
            let stateRaw = type["state"] as? String ?? "pre"
            let state: GameState = stateRaw == "in" ? .live : (stateRaw == "post" ? .final : .pre)

            var home: Competitor?
            var away: Competitor?
            for c in competitors {
                guard let tj = c["team"] as? [String: Any], let team = team(from: tj, league: league) else { continue }
                let score = (c["score"] as? String).flatMap(Int.init) ?? (c["score"] as? Int)
                let rank = ((c["curatedRank"] as? [String: Any])?["current"] as? Int).flatMap { $0 > 0 && $0 <= 25 ? $0 : nil }
                let isHome = (c["homeAway"] as? String) == "home"
                let entry = Competitor(team: team, score: state == .pre ? nil : score, isHome: isHome, rank: rank)
                if isHome { home = entry } else { away = entry }
            }
            guard let h = home, let a = away else { return nil }
            return Game(
                league: league,
                eventID: id,
                name: (e["shortName"] as? String) ?? (e["name"] as? String) ?? "",
                date: (e["date"] as? String).flatMap(parseDate) ?? Date(),
                state: state,
                statusName: type["name"] as? String ?? "",
                period: status["period"] as? Int ?? 0,
                clock: status["displayClock"] as? String ?? "",
                home: h,
                away: a
            )
        }
    }

    public static func parseTeams(_ data: Data, league: League) throws -> [Team] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sports = root["sports"] as? [[String: Any]],
              let leagues = sports.first?["leagues"] as? [[String: Any]],
              let teams = leagues.first?["teams"] as? [[String: Any]] else { return [] }
        return teams.compactMap { ($0["team"] as? [String: Any]).flatMap { team(from: $0, league: league) } }
            .sorted { $0.name < $1.name }
    }
}
