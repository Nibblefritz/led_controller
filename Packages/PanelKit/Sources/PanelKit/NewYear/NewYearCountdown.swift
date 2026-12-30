import Foundation

/// When the New Year's countdown runs, and what it is counting to.
public enum NewYearCountdown {
    /// How long "Happy New Year" stays up after midnight.
    public static let celebrationLasts: TimeInterval = 10 * 60
    /// This close to midnight the countdown beats everything, even a game.
    public static let finalStretch: TimeInterval = 10 * 60

    /// The midnight to count to: the next January 1st, or the one that has
    /// just passed while it's still being celebrated.
    public static func target(at now: Date, calendar: Calendar = .current) -> Date {
        let year = calendar.component(.year, from: now)
        let thisYear = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? now
        if now < thisYear.addingTimeInterval(celebrationLasts) { return thisYear }
        return calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? now
    }

    /// From `startMinute` on December 31st until the celebration ends.
    public static func isEveningActive(at now: Date, startMinute: Int, calendar: Calendar = .current) -> Bool {
        if isFinalStretch(at: now, calendar: calendar) { return true }
        let c = calendar.dateComponents([.month, .day, .hour, .minute], from: now)
        return c.month == 12 && c.day == 31 && (c.hour ?? 0) * 60 + (c.minute ?? 0) >= startMinute
    }

    /// The last minutes before midnight and the celebration after it.
    public static func isFinalStretch(at now: Date, calendar: Calendar = .current) -> Bool {
        target(at: now, calendar: calendar).timeIntervalSince(now) <= finalStretch
    }
}

/// One uploaded piece of the countdown.
///
/// The panel only plays looping GIFs and an upload takes seconds, so the
/// countdown is sent as clips timed to start when their upload finishes. The
/// last minute, the ball drop and the start of the celebration are a single
/// clip, so nothing is being uploaded when it matters.
public struct NewYearClip: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case ticking
        case finale
        case celebration
    }

    public var kind: Kind
    /// The moment the clip's first frame is right for.
    public var start: Date
    public var target: Date
    /// When the panel actually began playing it; nil if the upload failed.
    public var landedAt: Date?
    public var uploadSeconds: TimeInterval = 0
    /// Sent only to fix the timing of the clip before it.
    public var isCorrection = false

    /// Clips starting this close to midnight run right through it.
    public static let finaleLead: TimeInterval = 75
    public static let tickingLength: TimeInterval = 75
    /// Ticking clips are replaced this long after they start.
    public static let refreshAfter: TimeInterval = 55
    /// Aim to have the finale on the panel about a minute early.
    static let sendFinaleAt: TimeInterval = 70
    static let toleratedDrift: TimeInterval = 0.4

    public init(start: Date, target: Date) {
        self.start = start
        self.target = target
        let remaining = target.timeIntervalSince(start)
        kind = remaining <= 0 ? .celebration : (remaining <= Self.finaleLead ? .finale : .ticking)
    }

    /// How late the panel is showing the time, in seconds.
    public var drift: TimeInterval { landedAt.map { $0.timeIntervalSince(start) } ?? 0 }

    /// True when the clip runs noticeably early or late and hasn't already
    /// been corrected once.
    var needsCorrection: Bool { !isCorrection && abs(drift) > Self.toleratedDrift }

    /// Whether the clip is fine apart from running early or late, so its
    /// replacement counts as the one correction.
    public func needsReplacingOnlyForTiming(at now: Date, target newTarget: Date) -> Bool {
        var onTime = self
        onTime.landedAt = landedAt.map { _ in start }
        return needsReplacing(at: now, target: newTarget) && !onTime.needsReplacing(at: now, target: newTarget)
    }

    /// Whether another clip should be sent now.
    public func needsReplacing(at now: Date, target newTarget: Date) -> Bool {
        guard landedAt != nil, target == newTarget else { return true }
        let remaining = target.timeIntervalSince(now)
        switch kind {
        case .ticking:
            return remaining <= Self.sendFinaleAt || now.timeIntervalSince(start) >= Self.refreshAfter || needsCorrection
        case .finale:
            // Past midnight, swap in the looping celebration before the clip
            // comes round to the countdown again.
            if remaining <= -2 { return true }
            return needsCorrection && remaining > NewYearRenderer.dropSeconds + 5 + 2 * uploadSeconds
        case .celebration:
            return false
        }
    }
}
