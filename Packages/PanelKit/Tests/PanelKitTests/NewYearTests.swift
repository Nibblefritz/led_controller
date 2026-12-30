import XCTest
@testable import PanelKit

final class NewYearTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Denver")!
        return c
    }

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    var midnight: Date { date(2027, 1, 1) }

    func decide(_ now: Date, takeover: Bool = true, games: [Game] = [], followed: [Team] = [], hold: Date? = nil, pinned: Bool = false) -> PanelContent {
        var s = ControllerSettings()
        s.newYearTakeover = takeover
        s.followedTeams = followed
        return Scheduler.decide(SchedulerInput(now: now, settings: s, games: games, phoneHoldUntil: hold, newYearPinned: pinned, calendar: cal)).content
    }

    func testTarget() {
        XCTAssertEqual(NewYearCountdown.target(at: date(2026, 12, 28), calendar: cal), midnight)
        XCTAssertEqual(NewYearCountdown.target(at: date(2027, 1, 1, 0, 9), calendar: cal), midnight, "still celebrating")
        XCTAssertEqual(NewYearCountdown.target(at: date(2027, 1, 1, 0, 10), calendar: cal), date(2028, 1, 1))
    }

    /// The year on the panel is always the one being counted down to, and
    /// stays the same through midnight.
    func testShowsTheComingYear() {
        for year in [2026, 2027, 2030] {
            let next = year + 1
            for now in [date(year, 1, 1, 0, 10), date(year, 7, 4), date(year, 12, 29, 17), date(year, 12, 31, 20), date(year, 12, 31, 23, 59, 30), date(next, 1, 1, 0, 0, 5)] {
                let target = NewYearCountdown.target(at: now, calendar: cal)
                XCTAssertEqual(cal.component(.year, from: target), next)
                let shown = NewYearRenderer.clip(NewYearClip(start: now, target: target), calendar: cal).frames
                // The celebration clip restarts at midnight, so compare from there.
                let left = max(0, target.timeIntervalSince(now))
                XCTAssertTrue(shown[0] == NewYearRenderer.frame(remaining: left, year: next))
                XCTAssertFalse(shown.last! == NewYearRenderer.frame(remaining: left, year: year))
                if left > 0 {
                    XCTAssertFalse(shown[0] == NewYearRenderer.frame(remaining: left, year: year), "the year is visible")
                }
            }
        }
    }

    func testTakesOverOnNewYearsEveDespiteNightMode() {
        XCTAssertEqual(decide(date(2026, 12, 31, 19, 59)), .weather)
        XCTAssertEqual(decide(date(2026, 12, 31, 20)), .newYear)
        XCTAssertEqual(decide(date(2026, 12, 31, 23, 30)), .newYear, "night mode starts at 23:00")
        XCTAssertEqual(decide(date(2027, 1, 1, 0, 5)), .newYear)
        XCTAssertEqual(decide(date(2027, 1, 1, 0, 10)), .off)
        XCTAssertEqual(decide(date(2026, 12, 30, 23, 30)), .off)
        XCTAssertEqual(decide(date(2026, 12, 31, 23, 55), takeover: false), .off)
        XCTAssertEqual(decide(date(2026, 7, 4, 23, 55), pinned: true), .newYear)
    }

    func testGamesAndPhoneYieldOnlyForTheLastMinutes() {
        let uta = Team(league: .nhl, espnID: "1", abbreviation: "UTA", name: "Utah Mammoth", color: "6CACE4", alternateColor: "010101")
        let col = Team(league: .nhl, espnID: "2", abbreviation: "COL", name: "Colorado Avalanche", color: "6F263D", alternateColor: "236192")
        let g = Game(league: .nhl, eventID: "9", name: "", date: date(2026, 12, 31, 21), state: .live, period: 3, clock: "1:00",
                     home: Competitor(team: uta, score: 1, isHome: true), away: Competitor(team: col, score: 0, isHome: false))
        XCTAssertEqual(decide(date(2026, 12, 31, 23, 40), games: [g], followed: [uta]), .game(g.id))
        XCTAssertEqual(decide(date(2026, 12, 31, 23, 50), games: [g], followed: [uta]), .newYear)
        let hold = date(2027, 1, 1, 0, 30)
        XCTAssertEqual(decide(date(2026, 12, 31, 23, 40), hold: hold), .phoneHold)
        XCTAssertEqual(decide(date(2026, 12, 31, 23, 50), hold: hold), .newYear)
    }

    /// Whatever fraction of a second a clip starts on, every frame shows the
    /// right time, and the drop and midnight land exactly.
    func testClipsStayOnTheClock() {
        for fps in [2, 4, 5] {
            for lead in [30.0, 60.37, 74.99, 12.02, 8.61, 0.4, 500.73, 90_000.25] {
                let clip = NewYearClip(start: midnight.addingTimeInterval(-lead), target: midnight)
                let a = NewYearRenderer.clip(clip, fps: fps, calendar: cal)
                XCTAssertTrue(a.delays.allSatisfy { $0 >= 50 && $0 % 10 == 0 })
                let expected = clip.kind == .finale ? lead + NewYearRenderer.finaleTail : NewYearClip.tickingLength
                XCTAssertEqual(Double(a.totalDuration) / 1000, expected, accuracy: 0.011)
                // Sampled mid-tenth, away from frame edges, up to the slide.
                for ms in stride(from: 150, to: Int(max(0, lead - 11) * 1000), by: 1000) where ms < a.totalDuration {
                    let left = lead - Double(ms) / 1000
                    if abs(left - left.rounded()) < 0.06 { continue }
                    XCTAssertTrue(a.frame(at: ms) == NewYearRenderer.frame(remaining: left.rounded(.up), year: 2027), "\(left) left")
                }
                if clip.kind == .finale {
                    let flash = PixelImage(fill: RGB(255, 240, 200))
                    let zero = Int(lead * 1000)
                    XCTAssertTrue(a.frame(at: zero + 20) == flash, "midnight at \(lead), \(fps) fps")
                    XCTAssertFalse(a.frame(at: zero - 20) == flash)
                }
            }
        }
    }

    func testBallSparklesWhileWaiting() {
        XCTAssertFalse(ball(3000) == ball(2999))
        XCTAssertFalse(ball(20) == ball(19))
    }

    private func ball(_ remaining: Double) -> [RGB] {
        Array(NewYearRenderer.frame(remaining: remaining, year: 2027).pixels.prefix(12 * 32))
    }

    func testBallDropsOverTenSeconds() {
        func ballTop(_ remaining: Double) -> Int {
            let img = NewYearRenderer.frame(remaining: remaining, year: 2027)
            return (0..<32).first { y in (28...31).contains { img[$0, y] != .black } }!
        }
        let tops = stride(from: 10.0, to: 0, by: -0.2).map(ballTop)
        XCTAssertEqual(tops, tops.sorted())
        XCTAssertLessThanOrEqual(tops.first!, 4)
        XCTAssertGreaterThanOrEqual(tops.last!, 20)
    }

    /// Plays New Year's Eve second by second with slow, uneven uploads.
    func testMidnightIsNeverInterrupted() {
        var clip: NewYearClip?
        var now = midnight.addingTimeInterval(-600)
        var perUpload = 3.0 // first guess is wrong
        var n = 0
        var kinds: [NewYearClip.Kind] = []
        while now < midnight.addingTimeInterval(120) {
            if clip?.needsReplacing(at: now, target: midnight) ?? true {
                let actual = 9.0 + Double(n % 3) * 0.3
                var next = NewYearClip(start: now.addingTimeInterval(perUpload), target: midnight)
                next.isCorrection = clip?.needsReplacingOnlyForTiming(at: now, target: midnight) ?? false
                let left = midnight.timeIntervalSince(now)
                XCTAssertFalse(left < 15 && left > -2, "upload started \(left) s before midnight")
                now = now.addingTimeInterval(actual)
                if let old = clip, old.kind == .ticking {
                    XCTAssertLessThanOrEqual(now.timeIntervalSince(old.start), NewYearClip.tickingLength + 0.5, "old clip looped")
                }
                if clip?.kind == .finale, next.kind == .celebration {
                    XCTAssertLessThanOrEqual(now.timeIntervalSince(midnight), NewYearRenderer.finaleTail + 5)
                }
                next.landedAt = now
                next.uploadSeconds = actual
                perUpload = actual
                clip = next
                kinds.append(next.kind)
                n += 1
            }
            if abs(midnight.timeIntervalSince(now)) < 1 {
                XCTAssertEqual(clip?.kind, .finale)
                XCTAssertLessThan(abs(clip!.drift), 0.7)
            }
            now = now.addingTimeInterval(1)
        }
        XCTAssertEqual(kinds.last, .celebration)
        XCTAssertLessThan(n, 20)
    }

    func testOlderSettingsGetDefaults() throws {
        let s = try JSONDecoder().decode(ControllerSettings.self, from: Data(#"{"brightness": 42}"#.utf8))
        XCTAssertTrue(s.newYearTakeover)
        XCTAssertEqual(s.newYearStartMinute, 20 * 60)
        var t = ControllerSettings()
        t.playlist = [PlaylistItem(kind: .newYear, seconds: 30)]
        t.newYearTakeover = false
        XCTAssertEqual(try JSONDecoder().decode(ControllerSettings.self, from: JSONEncoder().encode(t)), t)
        XCTAssertEqual(Scheduler.decide(SchedulerInput(now: date(2026, 12, 28, 12), settings: t, games: [], calendar: cal)).content, .newYear)
    }
}
