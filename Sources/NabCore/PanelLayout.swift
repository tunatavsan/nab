import Foundation

/// The menu bar panel's geometry as numbers, so its height is known before SwiftUI lays it out. The app's
/// `PanelMetrics` owns the values; the rules below only combine them.
public struct PanelGeometry: Sendable, Equatable {
    public var ring: CGFloat
    public var gap: CGFloat
    public var cellPadding: CGFloat
    public var headerHeight: CGFloat
    public var headerGap: CGFloat
    public var rowHeight: CGFloat
    /// The "+N more" line under a full list.
    public var moreHeight: CGFloat
    public var emptyHeight: CGFloat
    public var actionsHeight: CGFloat
    public var menuRowHeight: CGFloat
    public var menuPadding: CGFloat
    /// A divider with its margins.
    public var ruleHeight: CGFloat

    public init(
        ring: CGFloat, gap: CGFloat, cellPadding: CGFloat, headerHeight: CGFloat, headerGap: CGFloat,
        rowHeight: CGFloat, moreHeight: CGFloat, emptyHeight: CGFloat, actionsHeight: CGFloat,
        menuRowHeight: CGFloat, menuPadding: CGFloat, ruleHeight: CGFloat
    ) {
        self.ring = ring
        self.gap = gap
        self.cellPadding = cellPadding
        self.headerHeight = headerHeight
        self.headerGap = headerGap
        self.rowHeight = rowHeight
        self.moreHeight = moreHeight
        self.emptyHeight = emptyHeight
        self.actionsHeight = actionsHeight
        self.menuRowHeight = menuRowHeight
        self.menuPadding = menuPadding
        self.ruleHeight = ruleHeight
    }
}

/// The number or duration badge on a thumbnail (U-34): the badge and its gap to the corner shrink with the picture,
/// so on a 72 pt thumbnail it no longer covers a large part of it.
public struct ThumbBadge: Sendable, Equatable {
    /// Thumbnails narrower than this draw the compact badge.
    public static let compactBelow: Double = 112

    /// The gap between the badge and the corner.
    public var inset: Double
    public var horizontal: Double
    public var vertical: Double
    /// Whether the badge uses the small figure font.
    public var compact: Bool

    public static func metrics(forWidth width: Double) -> ThumbBadge {
        width < compactBelow
            ? ThumbBadge(inset: 4, horizontal: 3, vertical: 1, compact: true)
            : ThumbBadge(inset: 8, horizontal: 6, vertical: 2, compact: false)
    }
}

/// What the menu bar panel lists and how tall it is (T3.2, T5.3).
public enum PanelLayout {
    /// The Answers cell shows this many chats at most.
    public static let maxAnswerRows = 3
    /// The session cell shows this many records before "+N more".
    public static let visibleTrayRows = 4

    /// The chats of the Answers cell: those being written first, then those not yet seen, then the rest as
    /// given (newest first); each once, at most `maxAnswerRows`.
    public static func answerChats(writing: [String], unseen: [String], recent: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for chat in writing + unseen + recent where seen.insert(chat).inserted {
            result.append(chat)
            if result.count == maxAnswerRows { break }
        }
        return result
    }

    /// The Answers cell: its padding, header and one row per chat shown. Nothing for no chats: the cell is not
    /// drawn.
    public static func answersHeight(rows: Int, in g: PanelGeometry) -> CGFloat {
        guard rows > 0 else { return 0 }
        return g.cellPadding * 2 + g.headerHeight + g.headerGap + CGFloat(min(rows, maxAnswerRows)) * g.rowHeight
    }

    /// How many records of a session do not fit under "+N more".
    public static func hiddenTrayRows(_ rows: Int) -> Int { max(0, rows - visibleTrayRows) }

    /// The rows ↑ and ↓ move through: the Answers rows, then the session's visible records.
    public static func keyRows(answers: Int, tray: Int) -> Int {
        min(max(answers, 0), maxAnswerRows) + min(max(tray, 0), visibleTrayRows)
    }

    /// The row an arrow key lands on (U-15): the first press of ↓ takes the first row and of ↑ the last; a step past
    /// either end stays where it is. Nothing without rows.
    public static func step(from row: Int?, by delta: Int, rows: Int) -> Int? {
        guard rows > 0 else { return nil }
        guard let row, (0..<rows).contains(row) else { return delta < 0 ? rows - 1 : 0 }
        return min(max(row + delta, 0), rows - 1)
    }

    /// The session list: up to four rows, a "+N more" line when there are more, the empty text without rows.
    public static func listHeight(rows: Int, in g: PanelGeometry) -> CGFloat {
        guard rows > 0 else { return g.emptyHeight }
        return CGFloat(min(rows, visibleTrayRows)) * g.rowHeight + (hiddenTrayRows(rows) > 0 ? g.moreHeight : 0)
    }

    public static func sessionHeight(rows: Int, in g: PanelGeometry) -> CGFloat {
        g.cellPadding * 2 + g.headerHeight + g.headerGap + listHeight(rows: rows, in: g)
    }

    /// Menu lines: front tab and paste only while the session has records (an empty session has them as tiles),
    /// then the divider, the library and settings.
    public static func menuHeight(sessionEmpty: Bool, in g: PanelGeometry) -> CGFloat {
        g.menuPadding * 2 + CGFloat(sessionEmpty ? 2 : 4) * g.menuRowHeight + g.ruleHeight
    }

    /// The whole panel: the Answers cell (with its gap) only when it has rows.
    public static func height(trayRows: Int, answerRows: Int, in g: PanelGeometry) -> CGFloat {
        let answers = answerRows > 0 ? answersHeight(rows: answerRows, in: g) + g.gap : 0
        return g.ring * 2 + answers + sessionHeight(rows: trayRows, in: g) + g.gap + g.actionsHeight + g.gap
            + menuHeight(sessionEmpty: trayRows == 0, in: g)
    }

    // MARK: Row text

    public enum AnswerPhase: Sendable { case writing, unseen, failed, read }

    /// The line under a chat's title: "Writing · 1 video", "Ready · 2 min ago · Opus", "Failed · …", or the time
    /// it was answered and the model.
    public static func subtitle(
        phase: AnswerPhase, scope: String, model: String?, date: Date, now: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        switch phase {
        case .writing: return "Writing · \(scope)"
        case .unseen: return join("Ready", ago(date, now: now, calendar: calendar), model)
        case .failed: return join("Failed", ago(date, now: now, calendar: calendar), nil)
        case .read: return join(clock(date, now: now, calendar: calendar), model, nil)
        }
    }

    private static func join(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

    /// "just now", "5 min ago", "3 hr ago"; the clock time once it is a day old.
    static func ago(_ date: Date, now: Date, calendar: Calendar) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) hr ago" }
        return clock(date, now: now, calendar: calendar)
    }

    /// "14:32" for today, "Dec 5" for another day.
    static func clock(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        let parts = calendar.dateComponents([.month, .day], from: date)
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[((parts.month ?? 1) - 1) % 12]) \(parts.day ?? 1)"
    }
}
