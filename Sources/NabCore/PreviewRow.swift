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

    /// The record the chat is about: its name, "+N" for each further one; the count in words when no name is known.
    public static func recordName(firstName: String?, count: Int, counted: String) -> String {
        guard let name = firstName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return counted
        }
        return name + (count > 1 ? " +\(count - 1)" : "")
    }

    /// The line under the title: the record's name and when, with the chat's state in front while it has one
    /// ("Writing", "Failed").
    public static func secondLine(name: String, when: String?, status: String? = nil) -> String {
        [status, name, when].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
