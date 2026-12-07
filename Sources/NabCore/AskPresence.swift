import Foundation

/// Where the Ask window is: gone, open, or shrunk to a pill that waits for an answer.
public enum AskPresence: Equatable, Sendable {
    case hidden
    case window
    case pill(PillPhase)
}

/// What the pill says about the answer.
public enum PillPhase: Equatable, Sendable {
    case working
    case ready
    case failed
}

public enum AskEvent: Equatable, Sendable {
    case outsideClick
    case escape
    case closeCommand
    case shortcut
    case pillClick
    case pillDismiss
    case answerFinished(failed: Bool)
    /// A new opening through `show(ids:/focus:)`.
    case opened
}

/// What the window knows when an event arrives.
public struct AskContext: Equatable, Sendable {
    /// The window's chat is streaming or waiting.
    public var busy: Bool
    public var pinned: Bool
    /// Seconds since the last timecode click, if any.
    public var sinceCitation: TimeInterval?

    public init(busy: Bool, pinned: Bool, sinceCitation: TimeInterval? = nil) {
        self.busy = busy
        self.pinned = pinned
        self.sinceCitation = sinceCitation
    }
}

extension AskPresence {
    /// The presence after an event. A pair not listed leaves the presence as it is.
    public static func next(_ presence: AskPresence, _ event: AskEvent, _ context: AskContext) -> AskPresence {
        if event == .opened { return .window }
        switch (presence, event) {
        case (.window, .outsideClick):
            if context.pinned { return .window }
            if context.busy { return .pill(.working) }
            return AskScope.closesOnOutsideClick(sinceCitation: context.sinceCitation) ? .hidden : .window
        case (.window, .escape), (.window, .shortcut):
            return context.busy ? .pill(.working) : .hidden
        case (.window, .closeCommand):
            return .hidden
        case (.hidden, .shortcut):
            return .window
        case (.pill(.working), .answerFinished(let failed)):
            return .pill(failed ? .failed : .ready)
        case (.pill, .pillClick), (.pill, .shortcut):
            return .window
        case (.pill, .pillDismiss):
            return .hidden
        default:
            return presence
        }
    }
}

/// The words of the pill.
public enum PillText {
    /// The title: the record's name for one record, "N items" for several.
    public static func title(names: [String]) -> String {
        names.count == 1 ? names[0] : "\(names.count) items"
    }

    /// The status: Reading until the first piece of text arrives, then Writing; ready names a summary or an answer.
    public static func status(_ phase: PillPhase, started: Bool, summary: Bool) -> String {
        switch phase {
        case .working: started ? "Writing" : "Reading"
        case .ready: summary ? "Summary ready" : "Answer ready"
        case .failed: "Couldn't answer"
        }
    }

    /// What VoiceOver reads for the pill button: "<title>, <status>".
    public static func accessibilityLabel(title: String, status: String) -> String {
        "\(title), \(status)"
    }
}
