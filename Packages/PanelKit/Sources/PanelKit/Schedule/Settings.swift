import Foundation

public enum PlaylistKind: Codable, Hashable, Sendable {
    case weather
    case multiScore
    case media(UUID)
    /// Claude and Antigravity usage limits (read on the Mac), one screen
    /// per tool, taking turns.
    case aiUsage
    /// Just one tool's usage screen, so each can be its own playlist item.
    case aiUsageTool(UsageTool)
    /// The New Year's Eve ball drop countdown.
    case newYear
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

/// A named list of things to cycle through when nothing else is on.
/// Several can be saved; one is playing at a time.
public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var items: [PlaylistItem]

    public init(id: UUID = UUID(), name: String, items: [PlaylistItem] = []) {
        self.id = id
        self.name = name
        self.items = items
    }

    public static let starterItems = [
        PlaylistItem(kind: .weather, seconds: 60),
        PlaylistItem(kind: .multiScore, seconds: 40),
    ]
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
    public var playlists: [Playlist] = [Playlist(name: "Everyday", items: Playlist.starterItems)]
    /// The playlist that's playing. Falls back to the first one.
    public var activePlaylistID: UUID?
    public var multiScoreLeagues: [League] = League.allCases
    public var location: HomeLocation = .saltLakeCity
    public var temperatureUnit: TemperatureUnit = .fahrenheit
    public var brightness: Int = 60
    public var celebrations: Bool = true
    /// Largest GIF the panel accepted in the size test, if it has been run.
    public var measuredGIFLimit: Int?
    public var keepMacAwake: Bool = true
    /// Show the ball drop on New Year's Eve without being asked, even in
    /// night mode.
    public var newYearTakeover: Bool = true
    /// When that starts on December 31st, in minutes after midnight.
    public var newYearStartMinute: Int = 20 * 60

    public init() {}

    enum CodingKeys: String, CodingKey {
        case followedTeams, pregameMinutes, nightMode, phoneHoldMinutes, playlists, activePlaylistID
        case multiScoreLeagues, location, temperatureUnit, brightness, celebrations, measuredGIFLimit, keepMacAwake
        case newYearTakeover, newYearStartMinute
    }

    enum LegacyKeys: String, CodingKey {
        case playlist
    }

    /// Reads settings saved by any earlier version: missing keys keep their
    /// defaults, and the old single playlist becomes the first named one.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ControllerSettings()
        followedTeams = try c.decodeIfPresent([Team].self, forKey: .followedTeams) ?? d.followedTeams
        pregameMinutes = try c.decodeIfPresent(Int.self, forKey: .pregameMinutes) ?? d.pregameMinutes
        nightMode = try c.decodeIfPresent(NightMode.self, forKey: .nightMode) ?? d.nightMode
        phoneHoldMinutes = try c.decodeIfPresent(Int.self, forKey: .phoneHoldMinutes) ?? d.phoneHoldMinutes
        multiScoreLeagues = try c.decodeIfPresent([League].self, forKey: .multiScoreLeagues) ?? d.multiScoreLeagues
        location = try c.decodeIfPresent(HomeLocation.self, forKey: .location) ?? d.location
        temperatureUnit = try c.decodeIfPresent(TemperatureUnit.self, forKey: .temperatureUnit) ?? d.temperatureUnit
        brightness = try c.decodeIfPresent(Int.self, forKey: .brightness) ?? d.brightness
        celebrations = try c.decodeIfPresent(Bool.self, forKey: .celebrations) ?? d.celebrations
        measuredGIFLimit = try c.decodeIfPresent(Int.self, forKey: .measuredGIFLimit)
        keepMacAwake = try c.decodeIfPresent(Bool.self, forKey: .keepMacAwake) ?? d.keepMacAwake
        newYearTakeover = try c.decodeIfPresent(Bool.self, forKey: .newYearTakeover) ?? d.newYearTakeover
        newYearStartMinute = try c.decodeIfPresent(Int.self, forKey: .newYearStartMinute) ?? d.newYearStartMinute
        activePlaylistID = try c.decodeIfPresent(UUID.self, forKey: .activePlaylistID)
        if let saved = try c.decodeIfPresent([Playlist].self, forKey: .playlists), !saved.isEmpty {
            playlists = saved
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            if let old = try legacy.decodeIfPresent([PlaylistItem].self, forKey: .playlist) {
                playlists = [Playlist(name: "Everyday", items: old)]
            } else {
                playlists = d.playlists
            }
        }
    }

    // MARK: Playlists

    public var activePlaylistIndex: Int? {
        guard !playlists.isEmpty else { return nil }
        return playlists.firstIndex { $0.id == activePlaylistID } ?? 0
    }

    public var activePlaylist: Playlist? {
        activePlaylistIndex.map { playlists[$0] }
    }

    /// The items of the playlist that's playing.
    public var playlist: [PlaylistItem] {
        get { activePlaylist?.items ?? [] }
        set {
            if let i = activePlaylistIndex {
                playlists[i].items = newValue
            } else {
                let p = Playlist(name: "Everyday", items: newValue)
                playlists = [p]
                activePlaylistID = p.id
            }
        }
    }

    /// Adds a playlist and returns it. New ones start empty, or as a copy.
    @discardableResult
    public mutating func addPlaylist(name: String, copying source: Playlist? = nil) -> Playlist {
        let items = source?.items.map { PlaylistItem(kind: $0.kind, seconds: $0.seconds) } ?? []
        let p = Playlist(name: uniquePlaylistName(name), items: items)
        playlists.append(p)
        return p
    }

    /// Removes a playlist. The last one can't be removed. If it was playing,
    /// the first remaining one plays.
    public mutating func removePlaylist(_ id: UUID) {
        guard playlists.count > 1 else { return }
        let wasActive = activePlaylist?.id == id
        playlists.removeAll { $0.id == id }
        if wasActive { activePlaylistID = playlists.first?.id }
    }

    /// Drops a deleted picture from every playlist.
    public mutating func removeMediaEverywhere(_ id: UUID) {
        for i in playlists.indices { playlists[i].items.removeAll { $0.kind == .media(id) } }
    }

    public func uniquePlaylistName(_ base: String) -> String {
        let taken = Set(playlists.map(\.name))
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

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
