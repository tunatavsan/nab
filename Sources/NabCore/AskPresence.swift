import Foundation

/// Where the Ask window is: gone or open. An answer being written does not change it; the stream goes on while
/// the window is gone (T2.1).
public enum AskPresence: Equatable, Sendable {
    case hidden
    case window
}

public enum AskEvent: Equatable, Sendable {
    case outsideClick
    case escape
    case closeCommand
    /// Another application came to the front (⌘-Tab, the Dock, Mission Control).
    case appSwitch
    case shortcut
    /// A new opening through `show(ids:/focus:)`.
    case opened
}

/// What the window knows when an event arrives.
public struct AskContext: Equatable, Sendable {
    public var pinned: Bool
    /// Seconds since the last timecode click, if any.
    public var sinceCitation: TimeInterval?

    public init(pinned: Bool, sinceCitation: TimeInterval? = nil) {
        self.pinned = pinned
        self.sinceCitation = sinceCitation
    }
}

extension AskPresence {
    /// The presence after an event. A pair not listed leaves the presence as it is.
    public static func next(_ presence: AskPresence, _ event: AskEvent, _ context: AskContext) -> AskPresence {
        switch (presence, event) {
        case (_, .opened):
            return .window
        case (.window, .outsideClick), (.window, .appSwitch):
            // Following a timecode brings the browser forward; that is not the user leaving.
            if context.pinned { return .window }
            return AskScope.closesOnOutsideClick(sinceCitation: context.sinceCitation) ? .hidden : .window
        case (.window, .escape), (.window, .shortcut), (.window, .closeCommand):
            return .hidden
        case (.hidden, .shortcut):
            return .window
        default:
            return presence
        }
    }
}

/// The words of the card the rack shows when an answer ends while the window is gone (T2.4).
public enum AnswerCardText {
    /// The title: the record's name for one record, "N items" for several.
    public static func title(names: [String]) -> String {
        names.count == 1 ? names[0] : "\(names.count) items"
    }

    /// What the card says: a summary or an answer is ready, or the answer failed.
    public static func status(failed: Bool, summary: Bool) -> String {
        failed ? "Couldn't answer" : summary ? "Summary ready" : "Answer ready"
    }

    /// What VoiceOver reads for the card button: "<title>, <status>" in lower case after the comma.
    public static func accessibilityLabel(title: String, status: String) -> String {
        "\(title), \(status.prefix(1).lowercased() + status.dropFirst())"
    }
}
