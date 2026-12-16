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

/// A block on the usage screen: a title and up to two meters.
public struct UsageSection: Equatable, Codable, Sendable {
    public var title: String
    public var color: RGB
    public var meters: [UsageMeter]
    /// Shown instead of meters when the numbers couldn't be read.
    public var problem: String?

    public init(title: String, color: RGB, meters: [UsageMeter], problem: String? = nil) {
        self.title = title
        self.color = color
        self.meters = meters
        self.problem = problem
    }

    public static let claudeColor = RGB(230, 120, 80)
    public static let geminiColor = RGB(70, 140, 255)
    public static let antigravityOtherColor = RGB(170, 110, 255)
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
        return UsageSection(title: "CLAUDE", color: UsageSection.claudeColor, meters: meters)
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
            let lower = name.lowercased()
            if lower.contains("gemini") {
                sections.insert(UsageSection(title: "GEMINI", color: UsageSection.geminiColor, meters: Array(meters.prefix(2))), at: 0)
            } else {
                sections.append(UsageSection(title: "AG C/GPT", color: UsageSection.antigravityOtherColor, meters: Array(meters.prefix(2))))
            }
        }
        guard !sections.isEmpty else { throw URLError(.cannotParseResponse) }
        return sections
    }
}

public enum UsageRenderer {
    /// Two sections per page. Each page shows bars, then the same numbers
    /// as percentages with time until reset.
    public static func render(_ sections: [UsageSection], now: Date = Date()) -> PixelAnimation {
        guard !sections.isEmpty else {
            var img = PixelImage()
            img.text("NO", centerX: 16, y: 9, font: .small, color: RGB(150, 150, 150))
            img.text("USAGE", centerX: 16, y: 16, font: .small, color: RGB(150, 150, 150))
            return PixelAnimation(still: img)
        }
        var frames: [PixelImage] = []
        var delays: [Int] = []
        for start in stride(from: 0, to: sections.count, by: 2) {
            let page = Array(sections[start..<min(start + 2, sections.count)])
            var bars = PixelImage(), numbers = PixelImage()
            for (i, s) in page.enumerated() {
                drawBars(&bars, s, y: i * 16)
                drawNumbers(&numbers, s, y: i * 16, now: now)
            }
            frames += [bars, numbers]
            delays += [8000, 6000]
        }
        return PixelAnimation(frames: frames, delays: delays)
    }

    /// Green when there's plenty left, through yellow, to red near the limit.
    public static func meterColor(_ used: Double) -> RGB {
        if used < 0.5 { return RGB(60, 200, 90).mixed(with: RGB(230, 210, 50), used / 0.5) }
        if used < 0.85 { return RGB(230, 210, 50).mixed(with: RGB(240, 120, 30), (used - 0.5) / 0.35) }
        return RGB(240, 120, 30).mixed(with: RGB(235, 30, 30), (used - 0.85) / 0.15)
    }

    static func drawHeader(_ img: inout PixelImage, _ s: UsageSection, y: Int) {
        img.text(s.title, x: 0, y: y, font: .small, color: s.color)
    }

    static func drawBars(_ img: inout PixelImage, _ s: UsageSection, y: Int) {
        drawHeader(&img, s, y: y)
        if s.meters.isEmpty {
            img.text("NO DATA", x: 0, y: y + 8, font: .small, color: RGB(110, 110, 110))
            return
        }
        for (row, m) in s.meters.prefix(2).enumerated() {
            let top = y + 6 + row * 5
            img.text(m.label, x: 0, y: top, font: .small, color: RGB(150, 150, 155))
            // Track and fill: 23 px wide, 3 px tall.
            let x0 = 9, w = 23
            img.fillRect(x: x0, y: top + 1, w: w, h: 3, RGB(30, 30, 38))
            let filled = Int((m.used * Double(w)).rounded())
            img.fillRect(x: x0, y: top + 1, w: filled, h: 3, meterColor(m.used))
        }
    }

    static func drawNumbers(_ img: inout PixelImage, _ s: UsageSection, y: Int, now: Date) {
        drawHeader(&img, s, y: y)
        if s.meters.isEmpty {
            img.text("NO DATA", x: 0, y: y + 8, font: .small, color: RGB(110, 110, 110))
            return
        }
        for (row, m) in s.meters.prefix(2).enumerated() {
            let top = y + 6 + row * 5
            let pct = "\(Int((m.used * 100).rounded()))%"
            img.text(pct, x: 0, y: top, font: .small, color: meterColor(m.used))
            if let r = m.resetsAt {
                let t = countdown(to: r, now: now)
                img.text(t, x: 32 - PixelFont.small.width(of: t), y: top, font: .small, color: RGB(120, 120, 130))
            }
        }
    }

    /// "45M", "3H", "2D": time until the limit resets.
    public static func countdown(to date: Date, now: Date) -> String {
        let s = max(0, date.timeIntervalSince(now))
        if s < 3600 { return "\(max(1, Int(s / 60)))M" }
        if s < 48 * 3600 { return "\(Int(s / 3600))H" }
        return "\(Int(s / 86400))D"
    }
}
