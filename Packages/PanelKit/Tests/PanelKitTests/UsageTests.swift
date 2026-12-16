import XCTest
@testable import PanelKit

final class UsageTests: XCTestCase {
    func testClaudeUsage() throws {
        let json = #"{"five_hour":{"utilization":42.0,"resets_at":"2026-12-16T21:00:00.123+00:00"},"seven_day":{"utilization":17,"resets_at":"2026-12-20T08:00:00+00:00"},"seven_day_opus":null}"#
        let s = try AIUsageParsing.claude(Data(json.utf8))
        XCTAssertEqual(s.meters.map(\.label), ["5H", "WK"])
        XCTAssertEqual(s.meters[0].used, 0.42, accuracy: 0.001)
        XCTAssertNotNil(s.meters[0].resetsAt)
        XCTAssertNotNil(s.meters[1].resetsAt)
    }

    func testAntigravityCLIReport() throws {
        let json = #"""
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"displayName":"Claude and GPT models","buckets":[
            {"bucketId":"claude-weekly","displayName":"Weekly","window":"WEEKLY","remaining":{"remainingFraction":0.8},"resetTime":"2026-12-20T00:00:00Z"},
            {"bucketId":"claude-5h","displayName":"5 hour","window":"FIVE_HOUR","remainingFraction":0.25}]},
          {"displayName":"Gemini Models","buckets":[
            {"bucketId":"gemini-5h","window":"FIVE_HOUR","remainingFraction":0.9,"resetTime":"2026-12-16T22:00:00Z"},
            {"bucketId":"gemini-weekly","window":"WEEKLY","remainingFraction":0.6}]}]}}}
        """#
        let sections = try AIUsageParsing.antigravity(Data(json.utf8))
        XCTAssertEqual(sections.map(\.title), ["GEMINI", "AG C/GPT"])
        XCTAssertEqual(sections[0].meters.map(\.label), ["5H", "WK"])
        XCTAssertEqual(sections[0].meters[0].used, 0.1, accuracy: 0.001)
        XCTAssertEqual(sections[1].meters[0].used, 0.75, accuracy: 0.001)
        XCTAssertEqual(sections[1].meters[1].used, 0.2, accuracy: 0.001)
    }

    func testUsageRenderPagesAndCountdown() {
        let now = Date()
        let a = UsageSection(title: "CLAUDE", color: UsageSection.claudeColor, meters: [UsageMeter(label: "5H", used: 0.42, resetsAt: now.addingTimeInterval(7300))])
        let b = UsageSection(title: "GEMINI", color: UsageSection.geminiColor, meters: [], problem: "x")
        let c = UsageSection(title: "AG C/GPT", color: UsageSection.antigravityOtherColor, meters: [UsageMeter(label: "WK", used: 0.9)])
        XCTAssertEqual(UsageRenderer.render([a, b, c], now: now).frames.count, 4)
        XCTAssertEqual(UsageRenderer.countdown(to: now.addingTimeInterval(7300), now: now), "2H")
        XCTAssertEqual(UsageRenderer.countdown(to: now.addingTimeInterval(600), now: now), "10M")
        XCTAssertLessThanOrEqual(PixelFont.small.width(of: "AG C/GPT"), 32)
    }
}
