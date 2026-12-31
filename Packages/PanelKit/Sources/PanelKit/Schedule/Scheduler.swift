import Foundation

/// What the panel should be showing.
public enum PanelContent: Equatable, Sendable {
    case off
    case game(String)
    case multiScore
    case weather
    case media(UUID)
    case aiUsage
    case aiUsageTool(UsageTool)
    /// The New Year's Eve ball drop countdown.
    case newYear
    /// The phone just sent something; leave it on screen.
    case phoneHold
}

public struct SchedulerInput {
    public var now: Date
    public var settings: ControllerSettings
    public var games: [Game]
    /// A game picked by hand, which beats everything.
    public var pickedGameID: String?
    /// When each game was first seen as final, to keep the final score up a little while.
    public var finalSeenAt: [String: Date]
    public var phoneHoldUntil: Date?
    /// The New Year's countdown was put up by hand; it beats everything.
    public var newYearPinned: Bool
    /// Followed-team games the user moved past by choosing a playlist or
    /// showing something by hand; they don't take over again.
    public var skippedGameIDs: Set<String>
    public var mediaExists: (UUID) -> Bool
    public var calendar: Calendar

    public init(now: Date, settings: ControllerSettings, games: [Game], pickedGameID: String? = nil, finalSeenAt: [String: Date] = [:], phoneHoldUntil: Date? = nil, newYearPinned: Bool = false, skippedGameIDs: Set<String> = [], mediaExists: @escaping (UUID) -> Bool = { _ in true }, calendar: Calendar = .current) {
        self.now = now
        self.settings = settings
        self.games = games
        self.pickedGameID = pickedGameID
        self.finalSeenAt = finalSeenAt
        self.phoneHoldUntil = phoneHoldUntil
        self.newYearPinned = newYearPinned
        self.skippedGameIDs = skippedGameIDs
        self.mediaExists = mediaExists
        self.calendar = calendar
    }
}

public struct SchedulerDecision: Equatable {
    public var content: PanelContent
    /// Plain-language reason, shown in the apps.
    public var reason: String
    /// True once a hand-picked game has finished and its final has been shown.
    public var pickedGameExpired: Bool = false

    public init(content: PanelContent, reason: String, pickedGameExpired: Bool = false) {
        self.content = content
        self.reason = reason
        self.pickedGameExpired = pickedGameExpired
    }
}

/// Decides what to show. Highest first:
/// 1. a game picked by hand, 2. a followed team's game (pregame, live, or a
/// fresh final) unless the user skipped it by choosing something else,
/// 3. night mode (off), 4. something just sent from the phone,
/// 5. the playlist that's playing (one of several saved ones).
///
/// The New Year's countdown sits on top of all that when put up by hand. On
/// New Year's Eve it also comes on by itself: above night mode and the
/// playlist all evening, and above everything for the last few minutes.
public enum Scheduler {
    public static let finalLingers: TimeInterval = 15 * 60
    public static let rotateLiveGamesEvery: TimeInterval = 20

    /// When a game that is now final ended. If we watched it end, that's now.
    /// If it was already final when first loaded (the app just started), guess
    /// from the start time, so an old final isn't treated as fresh.
    public static func finalTime(of game: Game, watchedItEnd: Bool, now: Date) -> Date {
        if watchedItEnd { return now }
        let typicalLength: TimeInterval = (game.league == .nhl ? 2.75 : 3.5) * 3600
        return min(now, game.date.addingTimeInterval(typicalLength))
    }

    public static func decide(_ input: SchedulerInput) -> SchedulerDecision {
        let now = input.now

        if input.newYearPinned {
            return SchedulerDecision(content: .newYear, reason: "New Year's countdown")
        }
        if input.settings.newYearTakeover, NewYearCountdown.isFinalStretch(at: now, calendar: input.calendar) {
            return SchedulerDecision(content: .newYear, reason: "New Year's countdown")
        }

        if let picked = input.pickedGameID {
            if let g = input.games.first(where: { $0.id == picked }) {
                let expired = g.state == .final && (input.finalSeenAt[g.id].map { now.timeIntervalSince($0) > finalLingers } ?? false)
                if !expired { return SchedulerDecision(content: .game(g.id), reason: "Showing the game you picked: \(g.name)") }
                return decideWithoutPick(input, pickedExpired: true)
            }
        }
        return decideWithoutPick(input, pickedExpired: false)
    }

    static func decideWithoutPick(_ input: SchedulerInput, pickedExpired: Bool) -> SchedulerDecision {
        let now = input.now
        let s = input.settings
        var d = decideCore(input, now: now, s: s)
        d.pickedGameExpired = pickedExpired
        return d
    }

    /// Followed-team games that would take over the panel right now (pregame,
    /// live or a fresh final), leaving out ones the user skipped.
    public static func takeoverGames(_ input: SchedulerInput) -> [Game] {
        let now = input.now
        let s = input.settings
        return input.games.filter { g in
            guard !input.skippedGameIDs.contains(g.id), s.followedTeams.contains(where: { g.involves($0) }) else { return false }
            switch g.state {
            case .live: return true
            case .pre: return g.date.timeIntervalSince(now) <= Double(s.pregameMinutes * 60) && g.date.timeIntervalSince(now) > -3 * 3600
            case .final: return input.finalSeenAt[g.id].map { now.timeIntervalSince($0) <= finalLingers } ?? false
            }
        }
    }

    static func decideCore(_ input: SchedulerInput, now: Date, s: ControllerSettings) -> SchedulerDecision {
        let followedGames = takeoverGames(input)
        // Live games come first; several at once take turns.
        let live = followedGames.filter { $0.state == .live }
        let pool = live.isEmpty ? followedGames : live
        if !pool.isEmpty {
            let sorted = pool.sorted { $0.id < $1.id }
            let slot = Int(now.timeIntervalSince1970 / rotateLiveGamesEvery) % sorted.count
            let g = sorted[slot]
            let what = g.state == .live ? "is playing" : (g.state == .pre ? "plays soon" : "just finished")
            let team = s.followedTeams.first { g.involves($0) }?.name ?? "Your team"
            return SchedulerDecision(content: .game(g.id), reason: "\(team) \(what)")
        }

        if s.newYearTakeover, NewYearCountdown.isEveningActive(at: now, startMinute: s.newYearStartMinute, calendar: input.calendar) {
            if let until = input.phoneHoldUntil, until > now {
                return SchedulerDecision(content: .phoneHold, reason: "Showing what you sent from your phone")
            }
            return SchedulerDecision(content: .newYear, reason: "New Year's countdown")
        }

        if s.nightMode.isActive(at: now, calendar: input.calendar) {
            return SchedulerDecision(content: .off, reason: "Night mode")
        }

        if let until = input.phoneHoldUntil, until > now {
            return SchedulerDecision(content: .phoneHold, reason: "Showing what you sent from your phone")
        }

        return playlistDecision(input, now: now, s: s)
    }

    static func playlistDecision(_ input: SchedulerInput, now: Date, s: ControllerSettings) -> SchedulerDecision {
        let hasMultiGames = input.games.contains { g in
            s.multiScoreLeagues.contains(g.league) && input.calendar.isDate(g.date, inSameDayAs: now)
        }
        let name = s.activePlaylist?.name ?? "Playlist"
        let items = s.playlist.filter { item in
            guard item.seconds > 0 else { return false }
            switch item.kind {
            case .weather, .aiUsage, .aiUsageTool, .newYear: return true
            case .multiScore: return hasMultiGames
            case .media(let id): return input.mediaExists(id)
            }
        }
        guard !items.isEmpty else { return SchedulerDecision(content: .weather, reason: "Weather (\(name) is empty)") }
        let total = items.reduce(0) { $0 + $1.seconds }
        var t = Int(now.timeIntervalSince1970) % total
        for item in items {
            if t < item.seconds {
                switch item.kind {
                case .weather: return SchedulerDecision(content: .weather, reason: "\(name): weather")
                case .multiScore: return SchedulerDecision(content: .multiScore, reason: "\(name): today's scores")
                case .media(let id): return SchedulerDecision(content: .media(id), reason: "\(name): saved picture")
                case .aiUsage: return SchedulerDecision(content: .aiUsage, reason: "\(name): AI usage")
                case .aiUsageTool(let tool): return SchedulerDecision(content: .aiUsageTool(tool), reason: "\(name): \(tool.title) usage")
                case .newYear: return SchedulerDecision(content: .newYear, reason: "\(name): New Year's countdown")
                }
            }
            t -= item.seconds
        }
        return SchedulerDecision(content: .weather, reason: "\(name): weather")
    }
}
