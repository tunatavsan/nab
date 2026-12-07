import Foundation
import Testing

@testable import NabCore

@Suite struct AskPresenceTests {
    private func ctx(pinned: Bool = false, since: TimeInterval? = nil) -> AskContext {
        AskContext(pinned: pinned, sinceCitation: since)
    }

    private func next(_ p: AskPresence, _ e: AskEvent, _ c: AskContext) -> AskPresence {
        AskPresence.next(p, e, c)
    }

    @Test func theTableRowByRow() {
        // 1. window · pin off | outsideClick -> hidden (citation guard: closesOnOutsideClick)
        #expect(next(.window, .outsideClick, ctx()) == .hidden)
        // 2. window · pin on | outsideClick -> window
        #expect(next(.window, .outsideClick, ctx(pinned: true)) == .window)
        // 2b. window · pin off | appSwitch -> hidden; pin on -> window
        #expect(next(.window, .appSwitch, ctx()) == .hidden)
        #expect(next(.window, .appSwitch, ctx(pinned: true)) == .window)
        // 3. window | escape · shortcut · closeCommand -> hidden
        for pinned in [false, true] {
            #expect(next(.window, .escape, ctx(pinned: pinned)) == .hidden)
            #expect(next(.window, .shortcut, ctx(pinned: pinned)) == .hidden)
            #expect(next(.window, .closeCommand, ctx(pinned: pinned)) == .hidden)
        }
        // 4. hidden | shortcut · opened -> window
        #expect(next(.hidden, .shortcut, ctx()) == .window)
        #expect(next(.hidden, .opened, ctx()) == .window)
        // 5. window | opened -> window
        #expect(next(.window, .opened, ctx()) == .window)
    }

    @Test func pairsOutsideTheTableChangeNothing() {
        for context in [ctx(), ctx(pinned: true), ctx(since: 1)] {
            for event in [AskEvent.escape, .outsideClick, .closeCommand, .appSwitch] {
                #expect(next(.hidden, event, context) == .hidden)
            }
        }
    }

    @Test func aCitationGuardKeepsTheWindowOnAnOutsideClick() {
        #expect(next(.window, .outsideClick, ctx(since: 1)) == .window)
        #expect(next(.window, .outsideClick, ctx(since: AskScope.citationGrace + 1)) == .hidden)
        // The browser coming forward after a timecode click is an app switch the guard covers too.
        #expect(next(.window, .appSwitch, ctx(since: 1)) == .window)
        #expect(next(.window, .appSwitch, ctx(since: AskScope.citationGrace + 1)) == .hidden)
    }

    @Test func theShortcutTargetFollowsTheFrontTabFirst() {
        // 1. The front tab's record wins over any chat.
        #expect(AskScope.shortcutTarget(frontTab: "e", writing: ["w"], unseen: ["u"]) == .entry("e"))
        // 2. No usable tab: the newest chat being written, then the newest not yet seen.
        #expect(AskScope.shortcutTarget(frontTab: nil, writing: ["w1", "w2"], unseen: ["u"]) == .conversation("w1"))
        #expect(AskScope.shortcutTarget(frontTab: nil, writing: [], unseen: ["u1", "u2"]) == .conversation("u1"))
        // 3. Nothing at all: the session.
        #expect(AskScope.shortcutTarget(frontTab: nil, writing: [], unseen: []) == .session)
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
        #expect(keys(busy: true) == ["esc", "⌘.", "⌘P"])
        #expect(keys(records: true) == ["esc", "⌘P", "⌘O"])
        #expect(keys(answer: true) == ["esc", "⌘P", "⌘C"])
        #expect(
            keys(empty: true, picker: true, busy: true, records: true, answer: true)
                == ["⌘↩", "⇥", "esc", "⌘.", "⌘P", "⌘O", "⌘C"])
    }

    @Test func escapeAlwaysSaysClose() {
        for busy in [false, true] {
            let hints = AskScope.hints(
                chatIsEmpty: false, scopePickerVisible: false, busy: busy, hasRecords: false, hasAnswer: false)
            #expect(hints.first { $0.key == "esc" }?.label == "Close")
        }
    }

    @Test func everyHintHasASpokenSentence() {
        let all = AskScope.hints(
            chatIsEmpty: true, scopePickerVisible: true, busy: true, hasRecords: true, hasAnswer: true)
        for hint in all {
            #expect(hint.spoken.hasSuffix("."))
            #expect(hint.spoken.contains(" "))
        }
    }
}

@Suite struct AnswerCardTextTests {
    @Test func theCardSaysWhatHappened() {
        #expect(AnswerCardText.title(names: ["Learn Python"]) == "Learn Python")
        #expect(AnswerCardText.title(names: ["a", "b"]) == "2 items")
        #expect(AnswerCardText.title(names: ["a", "b", "c"]) == "3 items")
        #expect(AnswerCardText.status(failed: false, summary: true) == "Summary ready")
        #expect(AnswerCardText.status(failed: false, summary: false) == "Answer ready")
        #expect(AnswerCardText.status(failed: true, summary: true) == "Couldn't answer")
        #expect(
            AnswerCardText.accessibilityLabel(title: "Learn Python", status: "Summary ready")
                == "Learn Python, summary ready")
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

    @Test func anIdleAnswerFitsItsContentUpToTheCeilingButNeverShrinksWhileTheChatIsOpen() {
        #expect(AskLayout.answerHeight(content: 120, previous: 0, busy: false, ceiling: 550) == 120)
        #expect(AskLayout.answerHeight(content: 120.4, previous: 0, busy: false, ceiling: 550) == 121)
        #expect(AskLayout.answerHeight(content: 120, previous: 288, busy: false, ceiling: 550) == 288)
        #expect(AskLayout.answerHeight(content: 900, previous: 0, busy: false, ceiling: 550) == 550)
        // A smaller screen lowers the ceiling, and the area with it.
        #expect(AskLayout.answerHeight(content: 300, previous: 500, busy: false, ceiling: 360) == 360)
    }

    @Test func theAnswerHeightSettlesInWholePointsAndCannotSwing() {
        for busy in [false, true] {
            for content in [120.2, 300.6, 387.0, 401.9] as [CGFloat] {
                let settled = AskLayout.answerHeight(content: content, previous: 0, busy: busy, ceiling: 621)
                #expect(settled == settled.rounded())
                #expect(
                    AskLayout.answerHeight(content: settled, previous: settled, busy: busy, ceiling: 621) == settled)
                // Half a point either way, as a text editor taking over the text can make it: nothing moves.
                for wobble in [-0.5, 0.5] as [CGFloat] {
                    let next = AskLayout.answerHeight(
                        content: content + wobble, previous: settled, busy: busy, ceiling: 621)
                    #expect(next == settled)
                }
                // Shorter content while the chat stays open: the area keeps its height.
                #expect(
                    AskLayout.answerHeight(content: content - 40, previous: settled, busy: busy, ceiling: 621)
                        == settled)
            }
        }
        for value in [0.2, 99.5, 387.0, 401.01] as [CGFloat] {
            #expect(AskLayout.fit(AskLayout.fit(value)) == AskLayout.fit(value))
        }
    }

    @Test func theWindowSetsAHeightOnceAndWaitsForTheMouseRelease() {
        #expect(AskLayout.heightStep(content: 400.3, current: 401, pressed: false) == .keep)
        #expect(AskLayout.heightStep(content: 400.6, current: 401, pressed: true) == .keep)
        // A window left at a fraction is not set again for half a point.
        #expect(AskLayout.heightStep(content: 400.2, current: 400.5, pressed: false) == .keep)
        #expect(AskLayout.heightStep(content: 449.2, current: 400, pressed: false) == .apply(450))
        #expect(AskLayout.heightStep(content: 360, current: 400, pressed: false) == .apply(360))
        #expect(AskLayout.heightStep(content: 449.2, current: 400, pressed: true) == .hold(450))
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

    @Test func theWindowOpensAtTheTopCentreOfTheScreen() {
        let size = CGSize(width: 700, height: 400)
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 900)
        #expect(AskLayout.defaultTopLeft(size: size, visible: visible, topOffset: 80) == CGPoint(x: 450, y: 820))
        // A second screen to the right, with a menu bar and a Dock: centred on its visible frame.
        let other = CGRect(x: 1600, y: 40, width: 1200, height: 760)
        #expect(AskLayout.defaultTopLeft(size: size, visible: other, topOffset: 80) == CGPoint(x: 1850, y: 720))
    }

    @Test func theHeaderShowsTheRowsTheRecordsNeed() {
        // One record, no picker: the chip leads the first line; there is no second line.
        #expect(AskLayout.headerRows(records: 1, pickerOffered: false) == .init(lead: .chips, chipsOnSecondRow: false))
        // A chat handed in from outside with several records and no picker: the chips lead as well.
        #expect(AskLayout.headerRows(records: 3, pickerOffered: false) == .init(lead: .chips, chipsOnSecondRow: false))
        // The picker leads and the chips go under it, for one record in scope or several.
        #expect(AskLayout.headerRows(records: 1, pickerOffered: true) == .init(lead: .picker, chipsOnSecondRow: true))
        #expect(AskLayout.headerRows(records: 4, pickerOffered: true) == .init(lead: .picker, chipsOnSecondRow: true))
        // Nothing in scope: no chips, no second line.
        #expect(AskLayout.headerRows(records: 0, pickerOffered: false) == .init(lead: .none, chipsOnSecondRow: false))
        #expect(AskLayout.headerRows(records: 0, pickerOffered: true) == .init(lead: .picker, chipsOnSecondRow: false))
    }

    @Test func theWindowDropsOnlyWhileAnAnswerIsWritten() {
        func style(_ event: AskEvent, writing: Bool = true, reduce: Bool = false, icon: Bool = true) -> AskCloseStyle {
            AskCloseStyle.choose(event: event, writing: writing, reduceMotion: reduce, iconKnown: icon)
        }
        // Writing: the way out is a drop, for the ways the user leaves.
        for event in [AskEvent.outsideClick, .appSwitch, .escape, .shortcut] {
            #expect(style(event) == .drop)
            // Reduce Motion, or no icon to drop toward: a fade only.
            #expect(style(event, reduce: true) == .fade)
            #expect(style(event, icon: false) == .fade)
            #expect(style(event, reduce: true, icon: false) == .fade)
            // Not writing: today's close, whatever else is true.
            for reduce in [false, true] {
                for icon in [false, true] {
                    #expect(style(event, writing: false, reduce: reduce, icon: icon) == .plain)
                }
            }
        }
        // The app's own navigation does not drop.
        #expect(style(.closeCommand) == .plain)
        #expect(style(.closeCommand, reduce: true) == .plain)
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

    // MARK: Hint fit

    @Test func aWideRowKeepsEveryHint() {
        let kept = HintFit.keep(widths: [60, 80, 90], priorities: [0, 1, 2], available: 300, spacing: 18)
        #expect(kept == [0, 1, 2])
        #expect(HintFit.keep(widths: [60, 80, 90], priorities: [0, 1, 2], available: 266, spacing: 18) == [0, 1, 2])
    }

    @Test func aMediumRowDropsTheLeastImportantHintFirst() {
        // Display order is not priority order: the middle hint matters least here.
        let widths: [CGFloat] = [60, 80, 90, 70]
        let priorities = [0, 3, 1, 2]
        #expect(HintFit.keep(widths: widths, priorities: priorities, available: 300, spacing: 18) == [0, 2, 3])
        #expect(HintFit.keep(widths: widths, priorities: priorities, available: 250, spacing: 18) == [0, 2])
    }

    @Test func aNarrowRowKeepsTheMostImportantHintAndNeverNone() {
        let widths: [CGFloat] = [60, 80, 90]
        #expect(HintFit.keep(widths: widths, priorities: [2, 1, 0], available: 100, spacing: 18) == [2])
        #expect(HintFit.keep(widths: widths, priorities: [2, 1, 0], available: 10, spacing: 18) == [2])
        #expect(HintFit.keep(widths: [], priorities: [], available: 10, spacing: 18).isEmpty)
    }

    @Test func equalPrioritiesDropTheLaterHintFirst() {
        #expect(HintFit.keep(widths: [50, 50, 50], priorities: [1, 1, 1], available: 120, spacing: 18) == [0, 1])
    }

    @Test func askHintsDropInTheDocumentedOrderAtFiveHundredSixtyPoints() {
        let all = AskScope.hints(
            chatIsEmpty: true, scopePickerVisible: true, busy: true, hasRecords: true, hasAnswer: true)
        let priorities = all.map { HintFit.askPriority($0.key) }
        #expect(HintFit.askOrder == ["esc", "⌘.", "⌘↩", "⇥", "⌘P", "⌘O", "⌘C"])
        // Each hint 100 pt wide: 560 pt holds five with 18 pt gaps (five need 590, four need 472).
        let kept = HintFit.keep(widths: all.map { _ in 100 }, priorities: priorities, available: 560, spacing: 18)
        #expect(kept.map { all[$0].key } == ["⌘↩", "⇥", "esc", "⌘."])
    }

    @Test func aKeyIsSplitIntoCaps() {
        #expect(HintFit.caps(of: "esc") == ["esc"])
        #expect(HintFit.caps(of: "⇥") == ["⇥"])
        #expect(HintFit.caps(of: "↑↓") == ["↑↓"])
        #expect(HintFit.caps(of: "⌘P") == ["⌘", "P"])
        #expect(HintFit.caps(of: "⌘.") == ["⌘", "."])
        #expect(HintFit.caps(of: "⌘↩") == ["⌘", "↩"])
        #expect(HintFit.caps(of: "⌘") == ["⌘"])
    }
}
