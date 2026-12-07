import CoreGraphics
import Foundation

/// The rules of a record page's player (T8.2) that need no view: how wide its column is, where it sits, and which
/// moments of the record's answers are listed under it.
public enum ThreadLayout {
    // MARK: Geometry

    /// The player's column takes this share of the content width, between `columnFloor` and `columnCeiling`.
    public static let columnShare: CGFloat = 0.46
    public static let columnFloor: CGFloat = 480
    public static let columnCeiling: CGFloat = 760
    /// The transcript beside the column never gets less than this.
    public static let transcriptFloor: CGFloat = 520
    /// A content width below this puts the player above the transcript.
    public static let stackBelow: CGFloat = 1000
    /// Stacked, the player takes at most this share of the window's height.
    public static let stackedHeightShare: CGFloat = 0.46
    /// Stacked, what is left beside a height-capped player holds the chips and moments only from this width on.
    public static let asideFloor: CGFloat = 240

    public enum Arrangement: Equatable, Sendable {
        /// The player's column beside the transcript, this wide (its padding included).
        case beside(column: CGFloat)
        /// The player above the transcript at this size; `leftover` is the width beside it left for chips and
        /// moments, 0 when it is too narrow to be of use.
        case above(player: CGSize, leftover: CGFloat)
    }

    /// The column's width for a content width: 46 % of it, kept within 480 … 760, and never so wide that the
    /// transcript beside it (after `gap`) falls under 520.
    public static func playerColumn(width: CGFloat, gap: CGFloat = 8) -> CGFloat {
        let wanted = min(columnCeiling, max(columnFloor, width * columnShare))
        return min(wanted, max(0, width - transcriptFloor - gap))
    }

    /// The player above the transcript: full width at 16:9, but no taller than 46 % of the window's height.
    /// `padding` is the room the cell keeps on each side, `gap` the space between the player and what sits beside it.
    public static func stackedPlayer(
        width: CGFloat, windowHeight: CGFloat, padding: CGFloat = 16, gap: CGFloat = 16
    ) -> (player: CGSize, leftover: CGFloat) {
        let full = max(0, width - 2 * padding)
        let height = min(full * 9 / 16, max(0, windowHeight) * stackedHeightShare)
        let player = CGSize(width: height * 16 / 9, height: height)
        let leftover = full - player.width - gap
        return (player, leftover >= asideFloor ? leftover : 0)
    }

    public static func arrangement(
        width: CGFloat, windowHeight: CGFloat, gap: CGFloat = 8, padding: CGFloat = 16
    ) -> Arrangement {
        guard width >= stackBelow else {
            let stacked = stackedPlayer(width: width, windowHeight: windowHeight, padding: padding, gap: padding)
            return .above(player: stacked.player, leftover: stacked.leftover)
        }
        return .beside(column: playerColumn(width: width, gap: gap))
    }

    // MARK: Moments

    /// A timestamp one of the record's answers quotes, with the sentence it was quoted in.
    public struct Moment: Hashable, Sendable, Identifiable {
        public let seconds: TimeInterval
        public let sentence: String
        public var id: Int { seconds.wholeSeconds }
    }

    /// The sentence is clipped to two lines of the list's text.
    public static let sentenceLines = 2
    public static let charactersPerLine = 60

    /// The moments the answers of one record's chat quote: failed and empty answers are skipped, a timestamp counts
    /// once (its first sentence stays), a timestamp past a day or one that names a second video is not this record's.
    /// Earliest first, the order of the video.
    public static func moments(in messages: [ChatMessage]) -> [Moment] {
        var found: [Moment] = []
        var seen: Set<Int> = []
        for message in messages where message.role == .assistant && !message.failed && !message.text.isEmpty {
            for line in message.text.split(whereSeparator: \.isNewline) {
                var previous = ""
                for raw in sentences(of: bare(String(line))) {
                    var plain = ChatPreview.plain(raw)
                    if plain.isEmpty { plain = previous } else { previous = plain }
                    for match in raw.matches(of: cite) {
                        let video = match.output.1.flatMap { Int($0) }
                        guard video == nil || video == 1,
                            let seconds = Citation.seconds(match.output.2), seconds <= Citation.maxSeconds,
                            seen.insert(seconds.wholeSeconds).inserted
                        else { continue }
                        found.append(Moment(seconds: seconds, sentence: clip(plain)))
                    }
                }
            }
        }
        return found.sorted { $0.seconds < $1.seconds }
    }

    /// The text cut to what two lines hold, at a word, with an ellipsis.
    public static func clip(_ text: String) -> String {
        let limit = sentenceLines * charactersPerLine
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        let cut = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    private static var cite: Regex<(Substring, Substring?, Substring)> {
        /\[(?:(\d{1,2})\s*[·,]?\s+)?(\d{1,2}(?::\d{2}){1,2})(?:\s*[–—-]\s*\d{1,2}(?::\d{2}){1,2})?\]/
    }

    /// A line without its list marker ("- ", "• ", "3. ").
    private static func bare(_ line: String) -> String {
        line.replacing(/^\s*(?:[-•]|\d{1,2}[.)])\s+/, with: "")
    }

    /// A line cut after each full stop, "!" or "?" that is followed by a space or ends the line.
    private static func sentences(of line: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(line)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let ends =
                ".!?".contains(character) && (index + 1 == characters.count || characters[index + 1].isWhitespace)
            if ends {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
