import Foundation

public enum PlaylistKind: Codable, Hashable, Sendable {
    case weather
    case multiScore
    case media(UUID)
    /// Claude and Antigravity usage limits (read on the Mac).
    case aiUsage
}

public struct PlaylistItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: PlaylistKind
    public var seconds: Int

    public init(id: UUID = UUID(), kind: PlaylistKind, seconds: Int) {
        self.id = id
        self.kind = kind
        self.seconds = seconds
    }
}

/// Minutes after midnight, e.g. 23:00 is 1380.
public struct NightMode: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var startMinute: Int
    public var endMinute: Int

    public init(enabled: Bool = true, startMinute: Int = 23 * 60, endMinute: Int = 7 * 60) {
        self.enabled = enabled
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    public func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, startMinute != endMinute else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if startMinute < endMinute { return m >= startMinute && m < endMinute }
        return m >= startMinute || m < endMinute // wraps past midnight
    }
}

/// Everything the Mac controller needs, saved as JSON.
public struct ControllerSettings: Codable, Equatable, Sendable {
    public var followedTeams: [Team] = []
    public var pregameMinutes: Int = 30
    public var nightMode = NightMode()
    public var phoneHoldMinutes: Int = 60
    public var playlist: [PlaylistItem] = [
        PlaylistItem(kind: .weather, seconds: 60),
        PlaylistItem(kind: .multiScore, seconds: 40),
    ]
    public var multiScoreLeagues: [League] = League.allCases
    public var location: HomeLocation = .saltLakeCity
    public var temperatureUnit: TemperatureUnit = .fahrenheit
    public var brightness: Int = 60
    public var celebrations: Bool = true
    /// Largest GIF the panel accepted in the size test, if it has been run.
    public var measuredGIFLimit: Int?
    public var keepMacAwake: Bool = true

    public init() {}

    /// Kyle's teams, matched against ESPN's team lists on first launch.
    public static let defaultTeamQueries: [(League, [String], String)] = [
        (.nhl, ["UTA", "UTAH", "UTM"], "Mammoth"),
        (.ncaaf, ["UTAH"], "Utah Utes"),
        (.nfl, ["SF"], "49ers"),
    ]

    public static func matchDefaultTeams(in teams: [Team]) -> [Team] {
        defaultTeamQueries.compactMap { league, abbrs, name in
            let pool = teams.filter { $0.league == league }
            return pool.first { $0.name.localizedCaseInsensitiveContains(name) }
                ?? pool.first { abbrs.contains($0.abbreviation) }
        }
    }

    /// Uploads larger than this are shrunk before sending. Until the panel
    /// has been measured, a cautious default is used.
    public var gifByteLimit: Int { measuredGIFLimit ?? 200 * 1024 }
}

public final class SettingsStore {
    let url: URL

    public init(fileName: String = "settings.json") {
        url = AppPaths.support.appendingPathComponent(fileName)
    }

    public func load() -> ControllerSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(ControllerSettings.self, from: data) else { return ControllerSettings() }
        return s
    }

    public func save(_ s: ControllerSettings) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(s).write(to: url, options: .atomic)
    }
}

public enum AppPaths {
    public static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("LEDPanel", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
