import XCTest
@testable import PanelKit

final class LogicTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Denver")!
        return c
    }()

    func date(_ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: h, minute: m))!
    }

    let utah = Team(league: .nhl, espnID: "129764", abbreviation: "UTA", name: "Utah Mammoth", color: "6CACE4")
    let col = Team(league: .nhl, espnID: "17", abbreviation: "COL", name: "Colorado Avalanche", color: "6F263D")
    let sf = Team(league: .nfl, espnID: "25", abbreviation: "SF", name: "San Francisco 49ers", color: "AA0000")
    let dal = Team(league: .nfl, espnID: "6", abbreviation: "DAL", name: "Dallas Cowboys", color: "002A5C")

    func game(_ away: Team, _ home: Team, _ state: GameState, at: Date, scores: (Int, Int)? = nil) -> Game {
        Game(league: home.league, eventID: "\(away.abbreviation)\(home.abbreviation)", name: "\(away.abbreviation) @ \(home.abbreviation)",
             date: at, state: state, period: state == .live ? 2 : 0, clock: "12:34",
             home: Competitor(team: home, score: scores?.1, isHome: true),
             away: Competitor(team: away, score: scores?.0, isHome: false))
    }

    func settings() -> ControllerSettings {
        var s = ControllerSettings()
        s.followedTeams = [utah, sf]
        s.nightMode = NightMode(enabled: true, startMinute: 23 * 60, endMinute: 7 * 60)
        return s
    }

    func decide(now: Date, games: [Game], picked: String? = nil, hold: Date? = nil, final: [String: Date] = [:]) -> SchedulerDecision {
        Scheduler.decide(SchedulerInput(now: now, settings: settings(), games: games, pickedGameID: picked, finalSeenAt: final, phoneHoldUntil: hold, calendar: cal))
    }

    func testNightModeWrapsMidnight() {
        let n = NightMode(enabled: true, startMinute: 23 * 60, endMinute: 7 * 60)
        XCTAssertTrue(n.isActive(at: date(23, 30), calendar: cal))
        XCTAssertTrue(n.isActive(at: date(2), calendar: cal))
        XCTAssertFalse(n.isActive(at: date(7), calendar: cal))
        XCTAssertFalse(n.isActive(at: date(15), calendar: cal))
    }

    func testFollowedLiveGameBeatsPlaylistAndNight() {
        let g = game(col, utah, .live, at: date(21), scores: (1, 2))
        XCTAssertEqual(decide(now: date(19), games: [g]).content, .game(g.id))
        XCTAssertEqual(decide(now: date(23, 40), games: [g]).content, .game(g.id), "a live game runs past night mode")
    }

    func testOldFinalIsNotFreshWhenAppStarts() {
        // Last night's game, first loaded at 1pm the next day.
        let g = game(dal, sf, .final, at: date(18, 15).addingTimeInterval(-86400), scores: (20, 27))
        let now = date(13)
        let ended = Scheduler.finalTime(of: g, watchedItEnd: false, now: now)
        XCTAssertNotEqual(decide(now: now, games: [g], final: [g.id: ended]).content, .game(g.id))
        // Watching it end still lingers on the final.
        let seen = Scheduler.finalTime(of: g, watchedItEnd: true, now: now)
        XCTAssertEqual(decide(now: now, games: [g], final: [g.id: seen]).content, .game(g.id))
        // Started just as a game is finishing: still counts as fresh.
        let recent = game(dal, sf, .final, at: now.addingTimeInterval(-3 * 3600))
        XCTAssertEqual(Scheduler.finalTime(of: recent, watchedItEnd: false, now: now), now)
    }

    func testNightModeTurnsOffOtherwise() {
        XCTAssertEqual(decide(now: date(23, 40), games: []).content, .off)
        XCTAssertEqual(decide(now: date(23, 40), games: [], hold: date(23, 59)).content, .off, "phone uploads don't override night mode")
    }

    func testPickedGameBeatsFollowedGame() {
        let mine = game(col, utah, .live, at: date(19))
        let other = game(dal, sf, .live, at: date(18))
        let pickedOther = game(sf, dal, .live, at: date(18))
        XCTAssertEqual(decide(now: date(19, 30), games: [mine, other, pickedOther], picked: pickedOther.id).content, .game(pickedOther.id))
    }

    func testPickedGameExpiresAfterFinal() {
        let g = game(dal, sf, .final, at: date(14), scores: (10, 31))
        let d = decide(now: date(18), games: [g], picked: g.id, final: [g.id: date(17)])
        XCTAssertTrue(d.pickedGameExpired)
        XCTAssertNotEqual(d.content, .game(g.id))
    }

    func testLiveGameBeatsPhoneHold() {
        let g = game(col, utah, .live, at: date(19))
        XCTAssertEqual(decide(now: date(19, 30), games: [g], hold: date(20)).content, .game(g.id))
        XCTAssertEqual(decide(now: date(15), games: [], hold: date(16)).content, .phoneHold)
    }

    func testSkippedGameGivesWayToChoiceButLaterGamesStillTakeOver() {
        let now = date(19, 30)
        let live = game(col, utah, .live, at: date(19))
        let later = game(dal, sf, .pre, at: date(21, 30))
        let input = SchedulerInput(now: now, settings: settings(), games: [live, later], calendar: cal)
        XCTAssertEqual(Scheduler.takeoverGames(input).map(\.id), [live.id], "only the game on now is set aside")

        var skipped = input
        skipped.skippedGameIDs = [live.id]
        XCTAssertEqual(Scheduler.decide(skipped).content, .weather, "the chosen playlist plays")
        skipped.phoneHoldUntil = date(20)
        XCTAssertEqual(Scheduler.decide(skipped).content, .phoneHold, "a picture shown by hand stays up")

        skipped.phoneHoldUntil = nil
        skipped.now = date(21, 15)
        XCTAssertEqual(Scheduler.decide(skipped).content, .game(later.id), "a game coming up later still takes over")
        skipped.pickedGameID = live.id
        XCTAssertEqual(Scheduler.decide(skipped).content, .game(live.id), "picking a skipped game shows it")
    }

    func testPregameWindow() {
        let g = game(col, utah, .pre, at: date(19))
        XCTAssertEqual(decide(now: date(18, 45), games: [g]).content, .game(g.id))
        XCTAssertNotEqual(decide(now: date(18), games: [g]).content, .game(g.id))
    }

    func testPlaylistSkipsScoresWithoutGames() {
        for minute in 0..<3 {
            XCTAssertEqual(decide(now: date(12, minute), games: []).content, .weather)
        }
    }

    func testStatusLines() {
        var g = game(col, utah, .live, at: date(19))
        XCTAssertEqual(g.statusLine(now: date(19), calendar: cal), "P2 12:34")
        g.period = 4
        XCTAssertEqual(g.statusLine(now: date(19), calendar: cal), "OT 12:34")
        g.state = .final
        XCTAssertEqual(g.statusLine(now: date(19), calendar: cal), "FINAL OT")
        let pre = game(dal, sf, .pre, at: date(18, 15))
        XCTAssertEqual(pre.statusLine(now: date(12), calendar: cal), "6:15P")
        for line in [g.statusLine(now: date(19), calendar: cal), pre.statusLine(now: date(12), calendar: cal)] {
            XCTAssertLessThanOrEqual(PixelFont.small.width(of: line), 32, line)
        }
    }

    func testTeamColorsStayVisible() {
        // Dallas navy is too dark for LEDs; it should be lifted.
        XCTAssertGreaterThanOrEqual(dal.displayColor.maxChannel, 150)
    }

    func testWMOCodes() {
        XCTAssertEqual(WeatherProvider.wmo(0, windKph: 5), .clear)
        XCTAssertEqual(WeatherProvider.wmo(0, windKph: 50), .windy)
        XCTAssertEqual(WeatherProvider.wmo(73, windKph: 5), .snow)
        XCTAssertEqual(WeatherProvider.wmo(95, windKph: 5), .thunderstorm)
    }

    func testOpenMeteoParsing() throws {
        let json = #"{"current":{"time":"2026-12-13T15:45","temperature_2m":-3.4,"weather_code":71,"is_day":1,"wind_speed_10m":12.0}}"#
        let w = try WeatherProvider.parseOpenMeteo(Data(json.utf8))
        XCTAssertEqual(w.condition, .snow)
        XCTAssertEqual(w.temperatureC, -3.4, accuracy: 0.01)
        XCTAssertTrue(w.isDaylight)
    }

    func testESPNParsing() throws {
        let json = #"""
        {"events":[{"id":"401","date":"2026-12-14T02:00Z","name":"Colorado Avalanche at Utah Mammoth","shortName":"COL @ UTA",
          "status":{"period":2,"displayClock":"8:15","type":{"state":"in","name":"STATUS_IN_PROGRESS"}},
          "competitions":[{"competitors":[
            {"homeAway":"home","score":"3","team":{"id":"129764","abbreviation":"UTA","displayName":"Utah Mammoth","color":"6cace4","alternateColor":"000000","logo":"https://a.espncdn.com/x.png"}},
            {"homeAway":"away","score":"1","team":{"id":"17","abbreviation":"COL","displayName":"Colorado Avalanche","color":"6f263d"}}
          ]}]}]}
        """#
        let games = try ESPNClient.parseScoreboard(Data(json.utf8), league: .nhl)
        XCTAssertEqual(games.count, 1)
        let g = games[0]
        XCTAssertEqual(g.state, .live)
        XCTAssertEqual(g.home.score, 3)
        XCTAssertEqual(g.away.team.abbreviation, "COL")
        XCTAssertEqual(g.statusLine(), "P2 8:15")
        XCTAssertNotNil(HandDrawnLogos.logo(for: g.home.team))
    }

    func testDefaultTeamsMatch() {
        let pool = [
            Team(league: .nhl, espnID: "1", abbreviation: "UTA", name: "Utah Mammoth"),
            Team(league: .ncaaf, espnID: "254", abbreviation: "UTAH", name: "Utah Utes"),
            Team(league: .ncaaf, espnID: "328", abbreviation: "USU", name: "Utah State Aggies"),
            Team(league: .nfl, espnID: "25", abbreviation: "SF", name: "San Francisco 49ers"),
        ]
        XCTAssertEqual(ControllerSettings.matchDefaultTeams(in: pool).map(\.espnID), ["1", "254", "25"])
    }

    func testAnimationLengthIsKeptWhenShrinking() {
        var frames: [PixelImage] = []
        for i in 0..<10 {
            var f = PixelImage()
            f.fillRect(x: i, y: 0, w: 3, h: 3, .white)
            frames.append(f)
        }
        let a = PixelAnimation(frames: frames, delays: Array(repeating: 100, count: 10))
        XCTAssertEqual(a.decimated(step: 3).totalDuration, 1000)
        XCTAssertEqual(a.decimated(step: 3).frames.count, 4)
        let dup = PixelAnimation(frames: [frames[0], frames[0], frames[1]], delays: [50, 70, 100])
        XCTAssertEqual(dup.mergingDuplicateFrames().delays, [120, 100])
    }

    func testWeatherScenesRender() {
        for c in SkyCondition.allCases {
            for day in [true, false] {
                for t in [-12.0, 2.0, 22.0, 35.0] {
                    let a = WeatherScene.render(WeatherSnapshot(condition: c, temperatureC: t, isDaylight: day), unit: .fahrenheit)
                    XCTAssertEqual(a.frames.count, WeatherScene.frameCount)
                    // Same input, same frames: nothing gets re-uploaded needlessly.
                    XCTAssertEqual(a, WeatherScene.render(WeatherSnapshot(condition: c, temperatureC: t, isDaylight: day), unit: .fahrenheit))
                }
            }
        }
    }

    func testMultiScoreFitsFourPerPage() {
        let games = (0..<6).map { i in game(col, utah, .live, at: date(19)).with(id: "\(i)") }
        let a = ScoreboardRenderer.multi(games)
        XCTAssertEqual(a.frames.count, 2)
    }

    // MARK: Playlists

    func testOldSingleplaylistSettingsBecomeANamedPlaylist() throws {
        let id = UUID()
        let json = """
        {"brightness": 42, "playlist": [{"id": "\(id.uuidString)", "kind": {"aiUsage": {}}, "seconds": 28}]}
        """
        let s = try JSONDecoder().decode(ControllerSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.brightness, 42)
        XCTAssertEqual(s.keepMacAwake, true, "missing keys keep their defaults")
        XCTAssertEqual(s.playlists.count, 1)
        XCTAssertEqual(s.playlist.map(\.kind), [.aiUsage])
    }

    func testPlaylistsRoundTrip() throws {
        var s = ControllerSettings()
        let game = s.addPlaylist(name: "Game day")
        s.activePlaylistID = game.id
        s.playlist = [PlaylistItem(kind: .multiScore, seconds: 30)]
        let back = try JSONDecoder().decode(ControllerSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.activePlaylist?.name, "Game day")
    }

    func testSwitchingPlaylistChangesRotation() {
        var s = settings()
        let usage = s.addPlaylist(name: "Work")
        s.activePlaylistID = usage.id
        s.playlist = [PlaylistItem(kind: .aiUsage, seconds: 20)]
        let now = date(12)
        var d = Scheduler.decide(SchedulerInput(now: now, settings: s, games: [], pickedGameID: nil, finalSeenAt: [:], phoneHoldUntil: nil, calendar: cal))
        XCTAssertEqual(d.content, .aiUsage)
        XCTAssertEqual(d.reason, "Work: AI usage")
        s.activePlaylistID = s.playlists[0].id
        d = Scheduler.decide(SchedulerInput(now: now, settings: s, games: [], pickedGameID: nil, finalSeenAt: [:], phoneHoldUntil: nil, calendar: cal))
        XCTAssertEqual(d.content, .weather)
    }

    func testRemovingPlaylists() {
        var s = ControllerSettings()
        let first = s.playlists[0]
        s.removePlaylist(first.id)
        XCTAssertEqual(s.playlists.count, 1, "the last playlist stays")
        let other = s.addPlaylist(name: "Everyday")
        XCTAssertEqual(other.name, "Everyday 2")
        s.activePlaylistID = other.id
        s.removePlaylist(other.id)
        XCTAssertEqual(s.activePlaylist?.id, first.id, "falls back when the playing one is removed")
    }

    func testDeletedPictureLeavesEveryPlaylist() {
        var s = ControllerSettings()
        let pic = UUID()
        s.playlist.append(PlaylistItem(kind: .media(pic), seconds: 20))
        let copy = s.addPlaylist(name: "Copy", copying: s.activePlaylist)
        XCTAssertTrue(s.playlists.last!.items.contains { $0.kind == .media(pic) })
        XCTAssertNotEqual(copy.items.first?.id, s.playlist.first?.id, "copies get their own item ids")
        s.removeMediaEverywhere(pic)
        XCTAssertFalse(s.playlists.contains { $0.items.contains { $0.kind == .media(pic) } })
    }
}

extension Game {
    func with(id: String) -> Game {
        var g = self
        g.eventID = id
        return g
    }

    func testGoalLampColor() {
        func lamp(_ c: String, _ a: String?) -> RGB {
            Team(league: .nhl, espnID: "x", abbreviation: "X", name: "X", color: c, alternateColor: a).goalLampColor
        }
        // A usable primary is kept, at full brightness.
        let utah = lamp("6CACE4", "010101")
        XCTAssertEqual(utah.maxChannel, 255)
        XCTAssertGreaterThan(utah.b, utah.r)
        // Navy primary glows blue rather than vanishing.
        let navy = lamp("041E42", "C8102E")
        XCTAssertEqual(navy.maxChannel, 255)
        XCTAssertGreaterThan(navy.b, navy.r)
        // Red primary falls to the alternate: Montreal blue, Calgary gold.
        let mtl = lamp("C41230", "013A81")
        XCTAssertGreaterThan(mtl.b, mtl.r)
        let cgy = lamp("DD1A32", "F1BE48")
        XCTAssertGreaterThan(cgy.g, cgy.b)
        // White primary skips to the alternate.
        XCTAssertGreaterThan(lamp("FFFFFF", "00843D").g, 200)
        // Red and white only: the next colour along, orange.
        XCTAssertEqual(lamp("CE1126", "FFFFFF"), RGB(255, 105, 0))
        XCTAssertEqual(lamp("CC0000", "000000"), RGB(255, 105, 0))
    }

    func testGoalLampAnimates() {
        let anim = ScoreboardRenderer.goalLamp(team: Team(league: .nhl, espnID: "1", abbreviation: "UTA", name: "Utah Mammoth", color: "6CACE4"))
        XCTAssertGreaterThan(Set(anim.frames.map(\.pixels)).count, 8)
    }
}
