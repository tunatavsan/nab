import Foundation

/// What a small preview row says about a chat, in the `Recent` menu and in the menu bar panel's Answers: a thumbnail
/// of its first record, the question (or "Summary") and a second line with the record's name and when.
public enum PreviewRow {
    /// A chat with several records shows two thumbnails, one behind the other.
    public static let maxThumbnails = 2

    /// The records whose thumbnails a chat shows: the first two that still exist, in the chat's order.
    public static func thumbnailIDs(_ entryIDs: [String], exists: (String) -> Bool = { _ in true }) -> [String] {
        Array(entryIDs.lazy.filter(exists).prefix(maxThumbnails))
    }

    /// The question the chat was asked; "Summary" when it only holds a summary (the record is named on the second
    /// line).
    public static func title(of chat: ChatPreview) -> String { chat.isSummary ? "Summary" : chat.title }

    /// The record the chat is about: its name and how many further records the chat covers; the count in words, and
    /// none further, when no name is known.
    public static func recordName(firstName: String?, count: Int, counted: String) -> (name: String, more: Int) {
        guard let name = firstName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return (counted, 0)
        }
        return (name, max(count - 1, 0))
    }

    /// The line under the title, in two parts. `head`, the chat's state while it has one ("Writing", "Failed") and
    /// the record's name, may be cut short at its end; `tail`, "+N" for the further records and when, always shows
    /// whole, so a long name never hides that a chat covers several records, or when it was.
    public struct SecondLine: Equatable, Sendable {
        public let head: String
        public let tail: String
        public var text: String { head + tail }
    }

    public static func secondLine(name: String, more: Int = 0, when: String?, status: String? = nil) -> SecondLine {
        let head = [status, name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        var tail = more > 0 ? " +\(more)" : ""
        if let when, !when.isEmpty { tail += " · " + when }
        return SecondLine(head: head, tail: tail)
    }
}
