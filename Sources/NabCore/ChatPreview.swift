import Foundation

/// A saved chat as a card shows it.
public struct ChatPreview: Identifiable, Sendable, Hashable {
    public struct Cite: Hashable, Sendable {
        /// 1-based position among the chat's videos; nil with one video.
        public let video: Int?
        public let seconds: TimeInterval
        public var label: String {
            (video.map { "\($0) · " } ?? "") + Timecode.string(seconds)
        }
    }

    public let id: String
    public let entryIDs: [String]
    public let title: String
    /// True when the chat was never asked a question of its own: it only holds the summary of its records.
    public let isSummary: Bool
    /// The first words of the last answer, markup and citations removed.
    public let excerpt: String
    /// The plain text of every answer, oldest first, for the search to look through.
    public let answers: [String]
    public let cites: [Cite]
    public let messageCount: Int
    public let model: String?
    public let updatedAt: Date

    /// `titleOf` names an entry; it is used for the title of a summary chat about one video. `tallyOf` counts what
    /// the chat is about by kind; unknown items count as videos.
    public init(
        _ chat: Conversation, titleOf: (String) -> String? = { _ in nil },
        tallyOf: ([String]) -> Tally = { Tally(videos: $0.count) }
    ) {
        id = chat.id
        entryIDs = chat.entryIDs
        messageCount = chat.messages.count
        updatedAt = chat.updatedAt
        let answer = chat.messages.last { $0.role == .assistant && !$0.failed && !$0.text.isEmpty }
        model = answer?.model
        excerpt = Self.plain(answer?.text ?? "")
        answers = chat.messages.filter { $0.role == .assistant && !$0.failed && !$0.text.isEmpty }
            .map { Self.plain($0.text) }
        cites = answer.map { Self.cites(in: $0.text) } ?? []
        if let question = chat.messages.first(where: { $0.role == .user && !$0.isSummaryRequest }) {
            title = Self.plain(question.text)
            isSummary = false
        } else {
            isSummary = true
            title = Self.summaryTitle(
                firstName: chat.entryIDs.first.flatMap(titleOf), count: chat.entryIDs.count,
                counted: RackText.count(tallyOf(chat.entryIDs)))
        }
    }

    /// The title of a summary chat, built from the record names so that two summaries differ: "Summary · Learn
    /// Python", "Summary · Learn Python +2". Without a name it falls back to what the chat is about.
    public static func summaryTitle(firstName: String?, count: Int, counted: String) -> String {
        guard let name = firstName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return "Summary of \(counted)"
        }
        return "Summary · " + name + (count > 1 ? " +\(count - 1)" : "")
    }

    /// Answer text as one plain line: no markdown marks, and no timestamps, each taken out with the space before it so
    /// that no space is left in front of the punctuation that followed it.
    static func plain(_ text: String) -> String {
        var result = text.replacing(
            /\s*\[(?:\d{1,2}\s*[·,]?\s+)?\d{1,2}(?::\d{2}){1,2}(?:\s*[–—-]\s*\d{1,2}(?::\d{2}){1,2})?\]/, with: "")
        result = result.replacing(/[*_`#>]+/, with: "")
        result = result.replacing(/\s+/, with: " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Up to two distinct timecodes quoted in an answer.
    static func cites(in text: String) -> [Cite] {
        var found: [Cite] = []
        for match in text.matches(of: /\[(?:(\d{1,2})\s*[·,]?\s+)?(\d{1,2}(?::\d{2}){1,2})/) {
            guard let seconds = Citation.seconds(match.output.2) else { continue }
            let cite = Cite(video: match.output.1.flatMap { Int($0) }, seconds: seconds)
            if !found.contains(cite) { found.append(cite) }
            if found.count == 2 { break }
        }
        return found
    }
}

/// Previews of saved chats, rebuilt only when a chat changes: building one runs four regex passes over its
/// last answer, and the sidebar and the search palette ask for every chat on every redraw.
/// A chat is the same while its `updatedAt`, its message count and (for a one-video chat) the video's title are.
public final class ChatPreviewCache {
    private struct Stamp: Equatable {
        let updatedAt: Date
        let messageCount: Int
        let videoTitle: String?
        let counted: String
    }

    private var stored: [String: (stamp: Stamp, preview: ChatPreview)] = [:]
    /// How many previews were built rather than reused; for tests.
    public private(set) var builds = 0

    public init() {}

    public func preview(
        for chat: Conversation, titleOf: (String) -> String? = { _ in nil },
        tallyOf: ([String]) -> Tally = { Tally(videos: $0.count) }
    ) -> ChatPreview {
        let stamp = Stamp(
            updatedAt: chat.updatedAt, messageCount: chat.messages.count,
            videoTitle: chat.entryIDs.first.flatMap(titleOf),
            counted: RackText.count(tallyOf(chat.entryIDs)))
        if let hit = stored[chat.id], hit.stamp == stamp { return hit.preview }
        let preview = ChatPreview(chat, titleOf: titleOf, tallyOf: tallyOf)
        stored[chat.id] = (stamp, preview)
        builds += 1
        return preview
    }

    /// Previews of the chats that have messages, in the order given.
    public func previews(
        for chats: [Conversation], titleOf: (String) -> String? = { _ in nil },
        tallyOf: ([String]) -> Tally = { Tally(videos: $0.count) }
    ) -> [ChatPreview] {
        chats.filter { !$0.messages.isEmpty }.map { preview(for: $0, titleOf: titleOf, tallyOf: tallyOf) }
    }
}
