import Foundation

/// One usage limit, e.g. Claude's 5-hour window.
public struct UsageMeter: Equatable, Codable, Sendable {
    /// Two characters, e.g. "5H" or "WK".
    public var label: String
    /// 0 = nothing used, 1 = limit reached.
    public var used: Double
    public var resetsAt: Date?

    public init(label: String, used: Double, resetsAt: Date? = nil) {
        self.label = label
        self.used = max(0, min(1, used))
        self.resetsAt = resetsAt
    }
}

/// Which tool a usage screen is for. `gemini` is Antigravity's Gemini quota
/// (its Claude/GPT quota group isn't shown).
public enum UsageTool: String, Codable, CaseIterable, Hashable, Sendable {
    case claude
    case gemini

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // "antigravity" was a separate screen for a few hours; it's the Gemini one now.
        self = UsageTool(rawValue: raw) ?? .gemini
    }

    /// Name used on the Mac (the panel shows the logo instead).
    public var title: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Antigravity (Gemini)"
        }
    }

    public var color: RGB {
        switch self {
        case .claude: return RGB(230, 120, 80)
        case .gemini: return RGB(70, 140, 255)
        }
    }

    /// 13x13 pixel logos shown side by side at the top of the screen.
    public var logos: [PixelImage] {
        switch self {
        case .claude: return [UsageLogos.image(.claude)]
        case .gemini: return [UsageLogos.image(.gemini), UsageLogos.image(.antigravity)]
        }
    }
}

/// One screen's worth of usage: a tool and its 5-hour and weekly meters.
public struct UsageSection: Equatable, Codable, Sendable {
    public var tool: UsageTool
    public var meters: [UsageMeter]
    /// Shown instead of meters when the numbers couldn't be read.
    public var problem: String?

    public init(tool: UsageTool, meters: [UsageMeter], problem: String? = nil) {
        self.tool = tool
        self.meters = meters
        self.problem = problem
    }

    public var title: String { tool.title }
    public var color: RGB { tool.color }
}

public enum AIUsageParsing {
    static func date(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        if let secs = Double(s) { return Date(timeIntervalSince1970: secs) }
        return nil
    }

    /// Claude's `/api/oauth/usage` answer: `five_hour` and `seven_day`,
    /// each with `utilization` (percent) and `resets_at`.
    public static func claude(_ data: Data) throws -> UsageSection {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        var meters: [UsageMeter] = []
        for (key, label) in [("five_hour", "5H"), ("seven_day", "WK")] {
            guard let w = root[key] as? [String: Any], let u = (w["utilization"] as? Double) ?? (w["utilization"] as? Int).map(Double.init) else { continue }
            meters.append(UsageMeter(label: label, used: u / 100, resetsAt: date(w["resets_at"] as? String)))
        }
        guard !meters.isEmpty else { throw URLError(.cannotParseResponse) }
        return UsageSection(tool: .claude, meters: meters)
    }

    /// `agy usage --json`: quota groups ("Gemini Models", "Claude and GPT
    /// models"), each with 5-hour and weekly buckets giving the fraction left.
    public static func antigravity(_ data: Data) throws -> [UsageSection] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let payload: [String: Any]? =
            ((root["command"] as? [String: Any])?["data"] as? [String: Any])
            ?? (root["response"] as? [String: Any])
            ?? (root["summary"] as? [String: Any])
            ?? (root["groups"] != nil ? root : nil)
        guard let groups = payload?["groups"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }

        var sections: [UsageSection] = []
        for g in groups {
            let name = (g["displayName"] as? String) ?? (g["display_name"] as? String) ?? (g["name"] as? String) ?? ""
            let buckets = (g["buckets"] as? [[String: Any]]) ?? []
            var meters: [UsageMeter] = []
            for b in buckets {
                if (b["disabled"] as? Bool) == true { continue }
                let remaining = (b["remainingFraction"] as? Double)
                    ?? (b["remaining_fraction"] as? Double)
                    ?? ((b["remaining"] as? [String: Any]).flatMap { r in
                        (r["remainingFraction"] as? Double) ?? (r["case"] as? String == "remainingFraction" ? r["value"] as? Double : nil)
                    })
                guard let remaining else { continue }
                let text = [b["window"], b["bucketId"], b["bucket_id"], b["displayName"], b["display_name"], b["id"]]
                    .compactMap { $0 as? String }.joined(separator: " ").lowercased()
                let label = text.contains("week") || text.contains("7d") || text.contains("seven") ? "WK" : "5H"
                let reset = date((b["resetTime"] as? String) ?? (b["reset_time"] as? String))
                    ?? (b["resetTime"] as? Double).map { Date(timeIntervalSince1970: $0) }
                meters.append(UsageMeter(label: label, used: 1 - remaining, resetsAt: reset))
            }
            guard !meters.isEmpty else { continue }
            meters.sort { $0.label < $1.label } // "5H" before "WK"
            // Only the Gemini quota is shown; the Claude/GPT group is skipped.
            if name.lowercased().contains("gemini") {
                sections.append(UsageSection(tool: .gemini, meters: Array(meters.prefix(2))))
            }
        }
        guard !sections.isEmpty else { throw URLError(.cannotParseResponse) }
        return sections
    }
}

public enum UsageRenderer {
    /// One screen per tool: its logo, then the 5-hour and weekly use as a
    /// percentage with a bar under each. Several tools take turns.
    public static func render(_ sections: [UsageSection], now: Date = Date()) -> PixelAnimation {
        guard !sections.isEmpty else {
            var img = PixelImage()
            img.text("NO", centerX: 16, y: 9, font: .small, color: RGB(150, 150, 150))
            img.text("USAGE", centerX: 16, y: 16, font: .small, color: RGB(150, 150, 150))
            return PixelAnimation(still: img)
        }
        let frames = sections.map { screen($0) }
        return PixelAnimation(frames: frames, delays: Array(repeating: 7000, count: frames.count))
    }

    /// Just one tool's screen, for a playlist item that shows a single tool.
    public static func render(_ sections: [UsageSection], tool: UsageTool) -> PixelAnimation {
        PixelAnimation(still: screen(sections.first { $0.tool == tool } ?? UsageSection(tool: tool, meters: [])))
    }

    /// Green when there's plenty left, through yellow, to red near the limit.
    public static func meterColor(_ used: Double) -> RGB {
        if used < 0.5 { return RGB(60, 200, 90).mixed(with: RGB(230, 210, 50), used / 0.5) }
        if used < 0.85 { return RGB(230, 210, 50).mixed(with: RGB(240, 120, 30), (used - 0.5) / 0.35) }
        return RGB(240, 120, 30).mixed(with: RGB(235, 30, 30), (used - 0.85) / 0.15)
    }

    /// Logo across the top (rows 0-12), then for each of 5H and WK a text
    /// row ("5H" left, "42%" right) and a full-width bar under it.
    public static func screen(_ s: UsageSection) -> PixelImage {
        var img = PixelImage()
        let logos = s.tool.logos, gap = 3
        var x = (32 - (logos.count * 13 + (logos.count - 1) * gap)) / 2
        for logo in logos {
            img.draw(logo, x: x, y: 0, transparent: .black)
            x += 13 + gap
        }
        let meters = ["5H", "WK"].compactMap { label in s.meters.first { $0.label == label } }
        if meters.isEmpty {
            img.text("NO", centerX: 16, y: 16, font: .small, color: RGB(110, 110, 110))
            img.text("DATA", centerX: 16, y: 23, font: .small, color: RGB(110, 110, 110))
            return img
        }
        for (row, m) in meters.enumerated() {
            let top = 14 + row * 9
            img.text(m.label, x: 0, y: top, font: .small, color: RGB(150, 150, 155))
            let pct = "\(Int((m.used * 100).rounded()))%"
            img.text(pct, x: 32 - PixelFont.small.width(of: pct), y: top, font: .small, color: meterColor(m.used))
            img.fillRect(x: 0, y: top + 6, w: 32, h: 2, RGB(30, 30, 38))
            let filled = m.used > 0 ? max(1, Int((m.used * 32).rounded())) : 0
            img.fillRect(x: 0, y: top + 6, w: filled, h: 2, meterColor(m.used))
        }
        return img
    }

    /// "45M", "3H", "2D": time until the limit resets.
    public static func countdown(to date: Date, now: Date) -> String {
        let s = max(0, date.timeIntervalSince(now))
        if s < 3600 { return "\(max(1, Int(s / 60)))M" }
        if s < 48 * 3600 { return "\(Int(s / 3600))H" }
        return "\(Int(s / 86400))D"
    }
}

/// Small pixel versions of each tool's logo.
public enum UsageLogos {
    enum Mark { case claude, gemini, antigravity }

    static func image(_ tool: Mark) -> PixelImage {
        var img = PixelImage(width: 13, height: 13)
        let rows = grids[tool]!
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() where ch != "." {
                img.set(x, y, color(tool, ch, x: x, y: y))
            }
        }
        return img
    }

    static func color(_ tool: Mark, _ ch: Character, x: Int, y: Int) -> RGB {
        switch tool {
        case .claude:
            // Terracotta rays with a lighter middle.
            return ch == "o" ? RGB(245, 150, 110) : RGB(217, 105, 70)
        case .gemini:
            // Blue at the top left fading to violet at the bottom right.
            return RGB(60, 130, 255).mixed(with: RGB(190, 100, 235), Double(x + y) / 24)
        case .antigravity:
            // Blue, green, yellow, red from left to right over the arch.
            let t = Double(x) / 12
            if t < 0.34 { return RGB(60, 130, 255).mixed(with: RGB(50, 190, 90), t / 0.34) }
            if t < 0.67 { return RGB(50, 190, 90).mixed(with: RGB(250, 190, 30), (t - 0.34) / 0.33) }
            return RGB(250, 190, 30).mixed(with: RGB(240, 70, 55), (t - 0.67) / 0.33)
        }
    }

    static let grids: [Mark: [String]] = [
        .claude: [
            "......#......",
            "..#...#...#..",
            "...#..#..#...",
            ".#..#.#.#..#.",
            "..#..ooo..#..",
            "....ooooo....",
            "#####ooo#####",
            "....ooooo....",
            "..#..ooo..#..",
            ".#..#.#.#..#.",
            "...#..#..#...",
            "..#...#...#..",
            "......#......",
        ],
        .gemini: [
            "......#......",
            "......#......",
            "......#......",
            ".....###.....",
            "....#####....",
            "...#######...",
            "#############",
            "...#######...",
            "....#####....",
            ".....###.....",
            "......#......",
            "......#......",
            "......#......",
        ],
        .antigravity: [
            ".............",
            ".....###.....",
            "....#####....",
            "...###.###...",
            "...##...##...",
            "..###...###..",
            "..##.....##..",
            ".###.....###.",
            ".##.......##.",
            "###.......###",
            "##.........##",
            "##.........##",
            ".............",
        ],
    ]
}
