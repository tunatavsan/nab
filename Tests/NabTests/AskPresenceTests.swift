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

    // MARK: Layout

    @Test func theAnswerCeilingFollowsTheScreenBetweenItsBounds() {
        #expect(AskLayout.ceiling(visibleHeight: 500) == 360)
        #expect(AskLayout.ceiling(visibleHeight: 1000) == 550)
        #expect(AskLayout.ceiling(visibleHeight: 1100) == 605)
        #expect(AskLayout.ceiling(visibleHeight: 1600) == 640)
    }

    @Test func theAnswerGrowsInStepsAndNeverShrinksWhileBusy() {
        func busy(_ content: CGFloat, _ previous: CGFloat) -> CGFloat {
            AskLayout.answerHeight(content: content, previous: previous, busy: true, ceiling: 550)
        }
        #expect(busy(100, 0) == 192)
        #expect(busy(192, 192) == 192)
        #expect(busy(193, 192) == 288)
        #expect(busy(120, 288) == 288)
        #expect(busy(900, 288) == 550)
    }

    @Test func anIdleAnswerFitsItsContentUpToTheCeiling() {
        #expect(AskLayout.answerHeight(content: 120, previous: 288, busy: false, ceiling: 550) == 120)
        #expect(AskLayout.answerHeight(content: 900, previous: 0, busy: false, ceiling: 550) == 550)
    }

    @Test func aWindowIsPulledUpWhenItsBottomWouldLeaveTheScreen() {
        // Visible frame 100...900.
        #expect(AskLayout.fittedTop(top: 800, height: 500, visibleMinY: 100, visibleMaxY: 900) == 800)
        #expect(AskLayout.fittedTop(top: 500, height: 500, visibleMinY: 100, visibleMaxY: 900) == 600)
        #expect(AskLayout.fittedTop(top: 1200, height: 500, visibleMinY: 100, visibleMaxY: 900) == 900)
        #expect(AskLayout.fittedTop(top: 500, height: 2000, visibleMinY: 100, visibleMaxY: 900) == 900)
    }

    @Test func theReadingPositionRule() {
        for event in [AskLayout.ScrollEvent.opened, .questionAdded] {
            #expect(AskLayout.scrollTarget(event, streaming: false, followsBottom: false) == .lastQuestion)
            #expect(AskLayout.scrollTarget(event, streaming: true, followsBottom: true) == .lastQuestion)
        }
        #expect(AskLayout.scrollTarget(.contentGrew, streaming: true, followsBottom: true) == .bottom)
        #expect(AskLayout.scrollTarget(.contentGrew, streaming: true, followsBottom: false) == .stay)
        #expect(AskLayout.scrollTarget(.contentGrew, streaming: false, followsBottom: true) == .stay)
    }

    private func chat(_ id: String, _ age: TimeInterval, messages: Int = 2) -> Conversation {
        var chat = Conversation(entryIDs: [id])
        for turn in 0..<messages {
            chat.messages.append(ChatMessage(role: turn % 2 == 0 ? .user : .assistant, text: "turn \(turn) of \(id)"))
        }
        chat.updatedAt = Date(timeIntervalSince1970: 1_000_000 - age)
        return chat
    }

    @Test func recentListsTheNewestEightChatsWithMessages() {
        var chats = (0..<10).map { chat("c\($0)", TimeInterval($0) * 10) }
        chats.shuffle()
        chats.append(chat("empty", 0, messages: 0))
        let ids = AskLayout.recent(chats.map { ChatPreview($0) }).map(\.id)
        #expect(ids == (0..<8).map { "c\($0)" })
        #expect(AskLayout.recent([]).isEmpty)
        #expect(AskLayout.recent([ChatPreview(chat("only", 0))]).map(\.id) == ["only"])
    }

    @Test func recentKeepsTheGivenOrderForEqualTimes() {
        let ids = AskLayout.recent(["b", "a", "c"].map { ChatPreview(chat($0, 5)) }).map(\.id)
        #expect(ids == ["b", "a", "c"])
    }

    @Test func aLongTitleIsClippedWithAnEllipsis() {
        #expect(AskLayout.clipped("short", to: 10) == "short")
        #expect(AskLayout.clipped("exactly ten", to: 11) == "exactly ten")
        #expect(AskLayout.clipped("a title that is far too long", to: 10) == "a title t…")
    }

    @Test func aWaitingQuestionNamesWhatItWaitsFor() {
        #expect(AskLayout.waitingLabel(titles: []) == "Waiting for the details")
        #expect(AskLayout.waitingLabel(titles: ["Learn Python"]) == "Waiting for “Learn Python”")
        #expect(AskLayout.waitingLabel(titles: ["Learn Python: from zero"]) == "Waiting for “Learn Python”")
        #expect(AskLayout.waitingLabel(titles: ["a", "b"]) == "Waiting for 2 items")
    }

    @Test func theChipRowShowsWhatFitsAndLeavesRoomForTheBadge() {
        func count(_ available: CGFloat, _ widths: [CGFloat] = [100, 100, 100]) -> Int {
            AskLayout.visibleChipCount(widths: widths, available: available, spacing: 6, badgeWidth: 40)
        }
        #expect(count(400) == 3)
        #expect(count(312) == 3)
        #expect(count(311) == 2)
        #expect(count(252) == 2)
        #expect(count(251) == 1)
        #expect(count(10) == 1)
        #expect(count(400, []) == 0)
    }

    @Test func aWindowIsFoundOnTheScreenItIsMostlyOn() {
        // Primary 1600×1000 at the origin; a second 1200×800 screen to its right, its bottom aligned with the primary's.
        let screens = [
            CGRect(x: 0, y: 0, width: 1600, height: 1000), CGRect(x: 1600, y: 200, width: 1200, height: 800),
        ]
        func index(_ window: CGRect) -> Int? {
            AskLayout.screenIndex(ofWindow: window, screens: screens, primaryHeight: 1000)
        }
        #expect(index(CGRect(x: 100, y: 100, width: 800, height: 600)) == 0)
        #expect(index(CGRect(x: 1700, y: 250, width: 500, height: 400)) == 1)
        #expect(index(CGRect(x: 1400, y: 300, width: 600, height: 400)) == 1)
        #expect(index(CGRect(x: 1100, y: 300, width: 600, height: 400)) == 0)
        #expect(index(CGRect(x: 5000, y: 0, width: 100, height: 100)) == nil)
        #expect(AskLayout.flipped(CGRect(x: 10, y: 100, width: 50, height: 200), primaryHeight: 1000).minY == 700)
    }

    @Test func theWindowOpensAtTheTopCentreOrWhereTheUserLeftIt() {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let size = CGSize(width: 700, height: 400)
        let home = AskLayout.topLeft(remembered: nil, size: size, visible: visible, topOffset: 80)
        #expect(home == CGPoint(x: 450, y: 820))
        let kept = AskLayout.topLeft(remembered: CGPoint(x: 100, y: 600), size: size, visible: visible, topOffset: 80)
        #expect(kept == CGPoint(x: 100, y: 600))
        // A screen that got smaller: the remembered place is pulled back in.
        let pulled = AskLayout.topLeft(
            remembered: CGPoint(x: 1500, y: 100), size: size, visible: visible, topOffset: 80)
        #expect(pulled == CGPoint(x: 900, y: 400))
    }

    @Test func theStripListsOtherChatsWritingFirstThenUnseen() {
        let strip = AskLayout.strip(writing: ["w1", "cur", "w2"], unseen: ["u1", "w1", "cur"], current: "cur")
        #expect(strip.rows == [.init(chat: "w1", kind: .writing), .init(chat: "w2", kind: .writing)])
        #expect(strip.more == 1)
        let ready = AskLayout.strip(writing: [], unseen: ["u1"], current: "cur")
        #expect(ready.rows == [.init(chat: "u1", kind: .ready)])
        #expect(ready.more == 0)
        #expect(AskLayout.strip(writing: ["cur"], unseen: ["cur"], current: "cur").rows.isEmpty)
        #expect(AskLayout.strip(writing: [], unseen: ["a", "b", "c", "d"], current: "x").more == 2)
    }
}
