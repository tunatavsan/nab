import CoreGraphics
import Foundation

/// The rules of the Ask window's inside that need no view: how tall the answer may grow, where a chat is read from,
/// which chats `Recent` lists, and where the window goes on a screen.
public enum AskLayout {
    // MARK: Height

    /// The answer area is never lower than this, whatever the screen.
    public static let ceilingFloor: CGFloat = 360
    /// ...and never higher than this.
    public static let ceilingTop: CGFloat = 640
    /// The share of the screen's visible height the answer area may take.
    public static let ceilingShare: CGFloat = 0.55
    /// While an answer is written the area grows in steps of this many points.
    public static let growthStep: CGFloat = 96

    /// How tall the answer area may get on a screen with this visible height.
    public static func ceiling(visibleHeight: CGFloat) -> CGFloat {
        min(ceilingTop, max(ceilingFloor, visibleHeight * ceilingShare))
    }

    /// A measured height as the layout uses it: whole points, so a fraction that comes and goes changes nothing.
    public static func fit(_ height: CGFloat) -> CGFloat { height.rounded(.up) }

    /// The height of the answer area, in whole points. While a chat stays open it never shrinks below `previous`,
    /// the tallest it has been, so it cannot swing between two heights; and it grows only for content at least a
    /// point taller. Idle it grows to fit the content; busy by whole steps, so the composer and its Stop button do
    /// not move on every chunk. Both stop at `ceiling`.
    public static func answerHeight(content: CGFloat, previous: CGFloat, busy: Bool, ceiling: CGFloat) -> CGFloat {
        let ceiling = ceiling.rounded(.down)
        guard content - previous >= 1 else { return min(previous, ceiling) }
        return min(ceiling, busy ? (content / growthStep).rounded(.up) * growthStep : fit(content))
    }

    /// What the window does with a new height for its content.
    public enum HeightStep: Equatable, Sendable {
        /// Within a point of the height it has: nothing, so the same height is never set twice.
        case keep
        case apply(CGFloat)
        /// A mouse button is down (a press, a selection being dragged): the height waits for the release.
        case hold(CGFloat)
    }

    public static func heightStep(content: CGFloat, current: CGFloat, pressed: Bool) -> HeightStep {
        let next = fit(content)
        guard abs(next - current) >= 1 else { return .keep }
        return pressed ? .hold(next) : .apply(next)
    }

    /// The top edge of a window `height` tall, kept so that its bottom stays above the visible frame's bottom
    /// (and its top below the visible frame's top).
    public static func fittedTop(top: CGFloat, height: CGFloat, visibleMinY: CGFloat, visibleMaxY: CGFloat) -> CGFloat {
        min(max(top, visibleMinY + height), visibleMaxY)
    }

    // MARK: Reading position

    /// Why the view may have to move.
    public enum ScrollEvent: Equatable, Sendable {
        /// The window opened on a chat, or the chat on show changed.
        case opened
        /// A question was sent.
        case questionAdded
        /// The content got taller (an answer is being written).
        case contentGrew
    }

    public enum ScrollTarget: Equatable, Sendable {
        /// The top of the last question, so a finished answer opens at its start.
        case lastQuestion
        case bottom
        /// Stay where the reader put the view.
        case stay
    }

    /// Opening and a new question go to the last question; growth follows the bottom only while an answer is being
    /// written and the reader was already at the bottom. A reader who scrolled up is left where they are.
    public static func scrollTarget(_ event: ScrollEvent, streaming: Bool, followsBottom: Bool) -> ScrollTarget {
        switch event {
        case .opened, .questionAdded: .lastQuestion
        case .contentGrew: streaming && followsBottom ? .bottom : .stay
        }
    }

    // MARK: Recent

    /// How many chats the `Recent` chip lists.
    public static let recentLimit = 8

    /// The chats `Recent` lists: newest first, empty ones left out, at most `recentLimit`.
    public static func recent(_ chats: [ChatPreview]) -> [ChatPreview] {
        let shown = chats.enumerated().filter { $0.element.messageCount > 0 }
        let ordered = shown.sorted {
            $0.element.updatedAt != $1.element.updatedAt
                ? $0.element.updatedAt > $1.element.updatedAt : $0.offset < $1.offset
        }
        return ordered.prefix(recentLimit).map(\.element)
    }

    /// A title cut to `limit` characters with an ellipsis, for a menu row.
    public static func clipped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return text.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: Pending strip

    /// A chat other than the one on show whose answer is being written or has not been seen.
    public struct StripRow: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case writing, ready }
        public let chat: String
        public let kind: Kind
    }

    /// How many rows the strip shows.
    public static let stripLimit = 2

    /// The strip under the header: chats being written first, then those with an unseen answer (each list newest
    /// first), the chat on show left out, at most `stripLimit` rows; `more` counts the rest.
    public static func strip(writing: [String], unseen: [String], current: String) -> (rows: [StripRow], more: Int) {
        var all: [StripRow] = writing.filter { $0 != current }.map { StripRow(chat: $0, kind: .writing) }
        for chat in unseen where chat != current && !writing.contains(chat) {
            all.append(StripRow(chat: chat, kind: .ready))
        }
        return (Array(all.prefix(stripLimit)), max(all.count - stripLimit, 0))
    }

    // MARK: Waiting

    /// What a question waits for: the name of the record being read, or a count when there are several.
    public static func waitingLabel(titles: [String]) -> String {
        switch titles.count {
        case 0: "Waiting for the details"
        case 1: "Waiting for “\(AskScope.shortTitle(titles[0]))”"
        default: "Waiting for \(titles.count) items"
        }
    }

    // MARK: Chips

    /// How many record chips fit on one line of `available` points, leaving room for a "+N" badge when some do not.
    /// At least one chip shows when there are any.
    public static func visibleChipCount(widths: [CGFloat], available: CGFloat, spacing: CGFloat, badgeWidth: CGFloat)
        -> Int
    {
        guard !widths.isEmpty else { return 0 }
        func used(_ count: Int) -> CGFloat {
            widths.prefix(count).reduce(0, +) + spacing * CGFloat(max(count - 1, 0))
        }
        if used(widths.count) <= available { return widths.count }
        for count in stride(from: widths.count - 1, through: 1, by: -1)
        where used(count) + spacing + badgeWidth <= available {
            return count
        }
        return 1
    }

    // MARK: Header

    /// What stands at the left of the header's first line, and whether the record chips take a second line (T8.7).
    public struct HeaderRows: Equatable, Sendable {
        public enum Lead: Equatable, Sendable {
            /// The scope picker (Session / latest).
            case picker
            /// The record chips: the first line's left side is theirs, in the picker's place.
            case chips
            /// Nothing: no picker and no records.
            case none
        }
        public let lead: Lead
        /// The record chips on a line of their own under the first.
        public let chipsOnSecondRow: Bool
    }

    /// Which lines the header shows. With the scope picker the chips go under it; without it (one record, or a chat
    /// handed in from outside) the chips stand where the picker would, so there is no second line.
    public static func headerRows(records: Int, pickerOffered: Bool) -> HeaderRows {
        if pickerOffered { return HeaderRows(lead: .picker, chipsOnSecondRow: records > 0) }
        return HeaderRows(lead: records > 0 ? .chips : .none, chipsOnSecondRow: false)
    }

    // MARK: Place

    /// `rect` (in display coordinates: origin at the top left of the primary display, y down) in screen
    /// coordinates (origin at the bottom left of the primary display, y up).
    public static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Which of the screens a window (in display coordinates) is mostly on; nil when it is on none.
    public static func screenIndex(ofWindow window: CGRect, screens: [CGRect], primaryHeight: CGFloat) -> Int? {
        let frame = flipped(window, primaryHeight: primaryHeight)
        var best: (index: Int, area: CGFloat)?
        for (index, screen) in screens.enumerated() {
            let overlap = screen.intersection(frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (index, area) }
        }
        return best?.index
    }

    /// Where the window's top left goes on a screen at every showing: centred horizontally, `topOffset` below the top
    /// edge of the visible frame. A drag moves the window for that showing only (T8.5).
    public static func defaultTopLeft(size: CGSize, visible: CGRect, topOffset: CGFloat) -> CGPoint {
        CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - topOffset)
    }
}
