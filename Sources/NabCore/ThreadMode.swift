import Foundation

/// What the body of a thread's page shows (T4.4). One record can show its answer or its text; several records always
/// show the answer, and their transcripts open in a drawer beside it.
public enum ThreadMode: Equatable, Sendable, CaseIterable {
    case answer, transcript, photos

    public var title: String {
        switch self {
        case .answer: "Answer"
        case .transcript: "Transcript"
        case .photos: "Photos"
        }
    }
}

/// The rules of the thread page, pure so every branch is a test.
public enum ThreadModeRule {
    /// The mode a page opens on. Several records: the answer, whatever the focus (a timecode opens the drawer instead).
    /// One record: what the opening asked for, else the answer when the chat has one, else the record itself
    /// (photos for a photo or clip, the transcript for anything read as text).
    public static func opening(count: Int, isMedia: Bool, hasAnswer: Bool, focus: ThreadFocus?) -> ThreadMode {
        guard count == 1 else { return .answer }
        let own: ThreadMode = isMedia ? .photos : .transcript
        switch focus {
        case .answer: return .answer
        case .transcript: return own
        case nil: return hasAnswer ? .answer : own
        }
    }

    /// The modes the header lets a person switch between; none for several records.
    public static func choices(count: Int, isMedia: Bool) -> [ThreadMode] {
        guard count == 1 else { return [] }
        return [.answer, isMedia ? .photos : .transcript]
    }

    /// Whether a transcript moment opens the drawer (several records, or a single one that shows its answer) instead
    /// of scrolling the transcript.
    public static func momentOpensDrawer(count: Int, mode: ThreadMode) -> Bool {
        count > 1 || mode == .answer
    }

    /// The header button of the transcript that leads to the answer: it starts the summary when there is none.
    public static func answerButton(hasAnswer: Bool) -> String { hasAnswer ? "Open answer" : "Summarize" }
}

/// The words of the thread page.
public enum ThreadText {
    /// The page header: the item's name, "This session", "Session · N items", or what the chat opened with.
    public static func title(
        count: Int, itemTitle: String?, isOpenSession: Bool, isSession: Bool, firstQuestion: String?, counted: String
    ) -> String {
        if count == 1 { return itemTitle ?? counted }
        if isOpenSession { return ThreadList.openTitle }
        if isSession { return "Session · \(count) items" }
        guard let firstQuestion else { return counted }
        return firstQuestion
    }

    /// The scope menu row that opens one record's own chat; choosing it leaves this chat (U-19).
    public static func onlyRow(title: String) -> String { "Only \(title) · opens its own chat" }

    /// The scope menu row that opens the chat of the whole set.
    public static func allRow(count: Int) -> String { "All \(count) · opens the shared chat" }

    /// The multi-selection page.
    public static func selected(_ count: Int) -> String { count == 1 ? "1 item selected" : "\(count) items selected" }

    /// "Ask about N" counts the ready records only: a record still being read has nothing to ask about.
    public static func askAbout(ready: Int) -> String { "Ask about \(ready)" }

    /// The header menu of a record that other chats mention.
    public static func inChats(_ count: Int) -> String { count == 1 ? "In 1 chat" : "In \(count) chats" }

    /// The chats that name `entryID` along with other records, newest first: the way from a record to the questions
    /// asked across it (U-12). The chat of the record alone and chats with nothing in them are left out.
    public static func chats(mentioning entryID: String, in chats: [Conversation]) -> [Conversation] {
        chats.filter { $0.entryIDs.count > 1 && $0.entryIDs.contains(entryID) && !$0.messages.isEmpty }
            .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    }
}
