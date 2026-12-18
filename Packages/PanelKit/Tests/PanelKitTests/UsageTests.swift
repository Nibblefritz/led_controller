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
        XCTAssertEqual(sections.map(\.tool), [.gemini])
        XCTAssertEqual(sections[0].meters.map(\.label), ["5H", "WK"])
        XCTAssertEqual(sections[0].meters[0].used, 0.1, accuracy: 0.001)
    }

    func testUsageRenderPagesAndCountdown() {
        let now = Date()
        let a = UsageSection(tool: .claude, meters: [UsageMeter(label: "5H", used: 0.42, resetsAt: now.addingTimeInterval(7300)), UsageMeter(label: "WK", used: 0.1)])
        let b = UsageSection(tool: .gemini, meters: [], problem: "x")
        // One screen per tool.
        XCTAssertEqual(UsageRenderer.render([a, b], now: now).frames.count, 2)
        // A single tool is a still of just that tool's screen.
        let only = UsageRenderer.render([a, b], tool: .claude)
        XCTAssertEqual(only.frames, [UsageRenderer.screen(a)])
        // Missing tools still get a screen (logo and "NO DATA").
        XCTAssertEqual(UsageRenderer.render([a], tool: .gemini).frames.count, 1)
        XCTAssertEqual(UsageRenderer.countdown(to: now.addingTimeInterval(7300), now: now), "2H")
        XCTAssertEqual(UsageRenderer.countdown(to: now.addingTimeInterval(600), now: now), "10M")
        XCTAssertLessThanOrEqual(PixelFont.small.width(of: "WK") + 2 + PixelFont.small.width(of: "100%"), 32)
    }

    func testUsageScreenBars() {
        let s = UsageSection(tool: .claude, meters: [UsageMeter(label: "5H", used: 0.5), UsageMeter(label: "WK", used: 1)])
        let img = UsageRenderer.screen(s)
        // 5H bar row (y 20): first half lit, second half the dark track.
        XCTAssertEqual(img[0, 20], UsageRenderer.meterColor(0.5))
        XCTAssertEqual(img[31, 20], RGB(30, 30, 38))
        // WK bar row (y 29) is full.
        XCTAssertEqual(img[31, 29], UsageRenderer.meterColor(1))
        // Logo sits in the top 13 rows.
        XCTAssertGreaterThan(img[15, 6].maxChannel, 100)
    }

    func testGeminiScreenShowsBothLogos() {
        let img = UsageRenderer.screen(UsageSection(tool: .gemini, meters: []))
        // Gemini sparkle centre (1+6, 6) and the Antigravity arch's top (17+6, 1).
        XCTAssertGreaterThan(img[7, 6].maxChannel, 100)
        XCTAssertGreaterThan(img[23, 1].maxChannel, 100)
    }

    func testOldAntigravityPlaylistItemBecomesGemini() throws {
        let json = #"{"aiUsageTool":{"_0":"antigravity"}}"#
        XCTAssertEqual(try JSONDecoder().decode(PlaylistKind.self, from: Data(json.utf8)), .aiUsageTool(.gemini))
    }

    func testSingleToolPlaylistItemRoundTrips() throws {
        var s = ControllerSettings()
        s.nightMode.enabled = false
        s.playlist = [PlaylistItem(kind: .aiUsageTool(.gemini), seconds: 10)]
        let back = try JSONDecoder().decode(ControllerSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.playlist.map(\.kind), [.aiUsageTool(.gemini)])
        let d = Scheduler.decide(SchedulerInput(now: Date(), settings: back, games: []))
        XCTAssertEqual(d.content, .aiUsageTool(.gemini))
    }
}

final class GeminiGIFMakerTests: XCTestCase {
    func testExtractsLastNonThoughtImage() throws {
        let a = Data([1, 2, 3]).base64EncodedString(), b = Data([9, 9]).base64EncodedString()
        let json = """
        {"candidates":[{"content":{"parts":[
          {"thought":true,"inlineData":{"mimeType":"image/png","data":"\(a)"}},
          {"text":"Here you go"},
          {"inline_data":{"mime_type":"image/png","data":"\(b)"}}]}}]}
        """
        XCTAssertEqual(try GeminiGIFMaker.extractImage(Data(json.utf8)), Data([9, 9]))
    }

    func testNoImageReportsText() {
        let json = #"{"candidates":[{"content":{"parts":[{"text":"I can't draw that."}]}}]}"#
        XCTAssertThrowsError(try GeminiGIFMaker.extractImage(Data(json.utf8)))
    }

    func testSlicesSpriteSheet() throws {
        var sheet = PixelImage(width: 90, height: 90)
        sheet.fillRect(x: 30, y: 0, w: 30, h: 30, .white) // second cell lit
        let cg = ImageCodec.cgImage(sheet)!
        let cells = GeminiGIFMaker.slice(cg, side: 3)
        XCTAssertEqual(cells.count, 9)
        let second = Resampler.render(cells[1], width: 4, height: 4, placement: .stretch)
        let first = Resampler.render(cells[0], width: 4, height: 4, placement: .stretch)
        XCTAssertGreaterThan(second[2, 2].maxChannel, 200)
        XCTAssertLessThan(first[2, 2].maxChannel, 30)
    }

    func testPromptMentionsGrid() {
        let p = GeminiGIFMaker.prompt(for: "a campfire", layout: .nine)
        XCTAssertTrue(p.contains("3 by 3"))
        XCTAssertTrue(p.contains("a campfire"))
    }
}
