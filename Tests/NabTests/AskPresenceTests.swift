import Foundation
import Testing

@testable import NabCore

@Suite struct AskPresenceTests {
    private func ctx(busy: Bool = false, pinned: Bool = false, since: TimeInterval? = nil) -> AskContext {
        AskContext(busy: busy, pinned: pinned, sinceCitation: since)
    }

    private func next(_ p: AskPresence, _ e: AskEvent, _ c: AskContext) -> AskPresence {
        AskPresence.next(p, e, c)
    }

    @Test func theTableRowByRow() {
        // 1. window · busy · pin off | outsideClick -> pill(.working)
        #expect(next(.window, .outsideClick, ctx(busy: true)) == .pill(.working))
        // 2. window · busy | escape · shortcut -> pill(.working)
        #expect(next(.window, .escape, ctx(busy: true)) == .pill(.working))
        #expect(next(.window, .shortcut, ctx(busy: true)) == .pill(.working))
        // 3. window · not busy · pin off | outsideClick -> hidden (citation guard: closesOnOutsideClick)
        #expect(next(.window, .outsideClick, ctx()) == .hidden)
        // 4. window · not busy | escape · shortcut -> hidden
        #expect(next(.window, .escape, ctx()) == .hidden)
        #expect(next(.window, .shortcut, ctx()) == .hidden)
        // 5. window · pin on (busy or not) | outsideClick -> window
        #expect(next(.window, .outsideClick, ctx(busy: true, pinned: true)) == .window)
        #expect(next(.window, .outsideClick, ctx(busy: false, pinned: true)) == .window)
        // 6. window · any | closeCommand -> hidden
        #expect(next(.window, .closeCommand, ctx(busy: true)) == .hidden)
        #expect(next(.window, .closeCommand, ctx(pinned: true)) == .hidden)
        #expect(next(.window, .closeCommand, ctx()) == .hidden)
        // 7. hidden | shortcut -> window
        #expect(next(.hidden, .shortcut, ctx()) == .window)
        // 8. pill(.working) | answerFinished(failed: false) -> pill(.ready)
        #expect(next(.pill(.working), .answerFinished(failed: false), ctx()) == .pill(.ready))
        // 9. pill(.working) | answerFinished(failed: true) -> pill(.failed)
        #expect(next(.pill(.working), .answerFinished(failed: true), ctx()) == .pill(.failed))
        // 10. pill(any) | pillClick · shortcut -> window
        for phase in [PillPhase.working, .ready, .failed] {
            #expect(next(.pill(phase), .pillClick, ctx()) == .window)
            #expect(next(.pill(phase), .shortcut, ctx()) == .window)
        }
        // 11. pill(any) | pillDismiss -> hidden
        for phase in [PillPhase.working, .ready, .failed] {
            #expect(next(.pill(phase), .pillDismiss, ctx()) == .hidden)
        }
        // 12. any | opened -> window
        for state in [AskPresence.hidden, .window, .pill(.working), .pill(.ready), .pill(.failed)] {
            #expect(next(state, .opened, ctx()) == .window)
        }
        // 13. hidden | answerFinished -> hidden
        #expect(next(.hidden, .answerFinished(failed: false), ctx()) == .hidden)
        #expect(next(.hidden, .answerFinished(failed: true), ctx()) == .hidden)
    }

    @Test func pairsOutsideTheTableChangeNothing() {
        for context in [ctx(), ctx(busy: true), ctx(pinned: true)] {
            for phase in [PillPhase.working, .ready, .failed] {
                for event in [AskEvent.escape, .outsideClick, .closeCommand] {
                    #expect(next(.pill(phase), event, context) == .pill(phase))
                }
            }
            for event in [AskEvent.escape, .outsideClick, .closeCommand, .pillClick, .pillDismiss] {
                #expect(next(.hidden, event, context) == .hidden)
            }
            #expect(next(.pill(.ready), .answerFinished(failed: true), context) == .pill(.ready))
            #expect(next(.pill(.failed), .answerFinished(failed: false), context) == .pill(.failed))
            #expect(next(.window, .pillClick, context) == .window)
            #expect(next(.window, .pillDismiss, context) == .window)
            #expect(next(.window, .answerFinished(failed: false), context) == .window)
        }
    }

    @Test func aCitationGuardKeepsTheWindowOnAnOutsideClick() {
        #expect(next(.window, .outsideClick, ctx(since: 1)) == .window)
        #expect(next(.window, .outsideClick, ctx(since: AskScope.citationGrace + 1)) == .hidden)
        // The guard is only for the idle row: a busy window still steps aside.
        #expect(next(.window, .outsideClick, ctx(busy: true, since: 1)) == .pill(.working))
    }

    @Test func theShortcutTargetHasThreePriorities() {
        #expect(AskScope.shortcutTarget(pill: "p", writing: ["w"], unseen: ["u"]) == .conversation("p"))
        #expect(AskScope.shortcutTarget(pill: nil, writing: ["w1", "w2"], unseen: ["u"]) == .conversation("w1"))
        #expect(AskScope.shortcutTarget(pill: nil, writing: [], unseen: ["u1", "u2"]) == .conversation("u1"))
        #expect(AskScope.shortcutTarget(pill: nil, writing: [], unseen: []) == .frontTab)
    }

    private func keys(
        empty: Bool = false, picker: Bool = false, busy: Bool = false, records: Bool = false, answer: Bool = false
    ) -> [String] {
        AskScope.hints(
            chatIsEmpty: empty, scopePickerVisible: picker, busy: busy, hasRecords: records, hasAnswer: answer
        ).map(\.key)
    }

    @Test func hintsFollowTheState() {
        #expect(keys() == ["esc", "⌘P"])
        #expect(keys(empty: true) == ["⌘↩", "esc", "⌘P"])
        #expect(keys(picker: true) == ["⇥", "esc", "⌘P"])
        #expect(keys(busy: true) == ["esc", "⌘W", "⌘.", "⌘P"])
        #expect(keys(records: true) == ["esc", "⌘P", "⌘O"])
        #expect(keys(answer: true) == ["esc", "⌘P", "⌘C"])
        #expect(
            keys(empty: true, picker: true, busy: true, records: true, answer: true)
                == ["⌘↩", "⇥", "esc", "⌘W", "⌘.", "⌘P", "⌘O", "⌘C"])
    }

    @Test func escapeLabelFollowsBusy() {
        func label(_ busy: Bool) -> String? {
            AskScope.hints(
                chatIsEmpty: false, scopePickerVisible: false, busy: busy, hasRecords: false, hasAnswer: false
            )
            .first { $0.key == "esc" }?.label
        }
        #expect(label(true) == "Step aside")
        #expect(label(false) == "Close")
    }

    @Test func everyHintHasASpokenSentence() {
        let all = AskScope.hints(
            chatIsEmpty: true, scopePickerVisible: true, busy: true, hasRecords: true, hasAnswer: true)
        for hint in all {
            #expect(hint.spoken.hasSuffix("."))
            #expect(hint.spoken.contains(" "))
        }
    }

    @Test func pillTextsSayWhatIsHappening() {
        #expect(PillText.title(names: ["Learn Python"]) == "Learn Python")
        #expect(PillText.title(names: ["a", "b"]) == "2 items")
        #expect(PillText.title(names: ["a", "b", "c"]) == "3 items")
        #expect(PillText.status(.working, started: false, summary: false) == "Reading")
        #expect(PillText.status(.working, started: true, summary: true) == "Writing")
        #expect(PillText.status(.ready, started: true, summary: true) == "Summary ready")
        #expect(PillText.status(.ready, started: true, summary: false) == "Answer ready")
        #expect(PillText.status(.failed, started: false, summary: true) == "Couldn't answer")
        #expect(PillText.accessibilityLabel(title: "Learn Python", status: "Writing") == "Learn Python, Writing")
    }
}
