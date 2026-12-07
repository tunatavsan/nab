import Foundation
import Testing

@testable import NabCore

@Suite("Thread list")
struct ThreadListTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private let locale = Locale(identifier: "en_GB")
    /// Thursday 15 Oct 2026, 15:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_792_076_400)

    private func entry(_ id: String, hoursAgo: Double, session: String?, source: String = "youtube") -> Entry {
        var e = Entry(
            id: "\(source):\(id)", url: URL(string: "https://example.com/\(id)")!,
            addedAt: now.addingTimeInterval(-hoursAgo * 3600))
        e.sessionID = session
        return e
    }

    private func chat(_ ids: [String], source: String = "youtube", hoursAgo: Double = 0, empty: Bool = false)
        -> Conversation
    {
        var c = Conversation(entryIDs: ids.map { "\(source):\($0)" })
        if !empty {
            c.messages = [ChatMessage(role: .user, text: "Why?"), ChatMessage(role: .assistant, text: "Because.")]
        }
        c.updatedAt = now.addingTimeInterval(-hoursAgo * 3600)
        return c
    }

    private func list(
        _ entries: [Entry], chats: [Conversation] = [], open: String? = nil, filter: ThreadFilter = .all
    ) -> [DaySection] {
        ThreadList.rows(
            entries: entries, sessions: SessionGrouping.groups(entries), chats: chats, filter: filter,
            openSessionID: open, now: now, calendar: calendar, locale: locale)
    }

    private func all(_ sections: [DaySection]) -> [ThreadRow] { sections.flatMap(\.rows) }

    @Test func aSessionWithOneItemIsShownAsThatItem() {
        let rows = all(list([entry("a", hoursAgo: 1, session: "s1")], open: "s1"))
        #expect(rows.count == 1)
        #expect(rows[0].kind == .item)
        #expect(rows[0].id == "youtube:a")
        #expect(rows[0].children.isEmpty)
    }

    @Test func aSessionWithSeveralItemsKeepsThemInTheOrderTheyWereAdded() {
        let entries = [entry("a", hoursAgo: 1, session: "s1"), entry("b", hoursAgo: 3, session: "s1")]
        let rows = all(list(entries))
        #expect(rows.count == 1)
        #expect(rows[0].kind == .session(open: false))
        #expect(rows[0].children.map(\.id) == ["youtube:b", "youtube:a"])
        #expect(rows[0].children.allSatisfy { $0.kind == .item })
        #expect(rows[0].id == Conversation.id(for: ["youtube:a", "youtube:b"]))
    }

    @Test func aChatThatMatchesNoSessionIsAChatRow() {
        let entries = [
            entry("a", hoursAgo: 5, session: "s1"), entry("b", hoursAgo: 6, session: "s2"),
        ]
        let rows = all(list(entries, chats: [chat(["a", "b"], hoursAgo: 2)]))
        let chats = rows.filter { $0.kind == .chat }
        #expect(chats.count == 1)
        #expect(chats[0].entryIDs == ["youtube:a", "youtube:b"])
        #expect(chats[0].answers == 1)
        #expect(rows.filter { $0.kind == .item }.count == 2)
    }

    @Test func aChatOnTheSetOfASessionIsNotARowOfItsOwn() {
        let entries = [entry("a", hoursAgo: 1, session: "s1"), entry("b", hoursAgo: 2, session: "s1")]
        let rows = all(list(entries, chats: [chat(["b", "a"])]))
        #expect(rows.count == 1)
        #expect(rows[0].kind == .session(open: false))
    }

    @Test func aChatWithNothingInItOrWithAMissingItemIsNotListed() {
        let entries = [entry("a", hoursAgo: 5, session: "s1"), entry("b", hoursAgo: 6, session: "s2")]
        let rows = all(list(entries, chats: [chat(["a", "b"], empty: true), chat(["a", "gone"])]))
        #expect(rows.allSatisfy { $0.kind == .item })
        #expect(rows.allSatisfy { $0.answers == 0 })
    }

    @Test func theOpenSessionComesFirstEvenWhenOlder() {
        let entries = [
            entry("a", hoursAgo: 30, session: "old"), entry("b", hoursAgo: 31, session: "old"),
            entry("c", hoursAgo: 1, session: "new"),
        ]
        let sections = list(entries, open: "old")
        #expect(sections.count == 2)
        #expect(sections[0].title == ThreadList.openTitle)
        #expect(sections[0].rows.map(\.kind) == [.session(open: true)])
        #expect(sections[1].rows.map(\.id) == ["youtube:c"])
    }

    @Test func theAnswersFilterKeepsRowsWithAnAnswer() {
        let entries = [
            entry("a", hoursAgo: 1, session: "s1"), entry("b", hoursAgo: 2, session: "s2"),
            entry("c", hoursAgo: 3, session: "s3"),
        ]
        let rows = all(list(entries, chats: [chat(["b"])], filter: .answers))
        #expect(rows.map(\.id) == ["youtube:b"])
        #expect(all(list(entries, filter: .answers)).isEmpty)
    }

    @Test func theSourceFilterKeepsThatSourceAndTrimsSessions() {
        let entries = [
            entry("a", hoursAgo: 1, session: "s1"), entry("p", hoursAgo: 2, session: "s1", source: "pinterest"),
            entry("q", hoursAgo: 3, session: "s1", source: "pinterest"), entry("z", hoursAgo: 4, session: "s2"),
            entry("y", hoursAgo: 5, session: "s3", source: "pinterest"),
        ]
        let rows = all(list(entries, filter: .source("pinterest")))
        #expect(
            Set(rows.map(\.id)) == ["pinterest:y", Conversation.id(for: ["youtube:a", "pinterest:p", "pinterest:q"])])
        let session = rows.first { $0.kind == .session(open: false) }
        #expect(session?.children.map(\.id) == ["pinterest:q", "pinterest:p"])
        #expect(session?.entryIDs.count == 3)
    }

    @Test func theSourcesInTheLibraryAreListedMostItemsFirst() {
        let entries = [
            entry("a", hoursAgo: 1, session: "s1", source: "pinterest"), entry("b", hoursAgo: 2, session: "s2"),
            entry("c", hoursAgo: 3, session: "s3"), entry("d", hoursAgo: 4, session: "s4", source: "vimeo"),
        ]
        #expect(ThreadList.sources(in: entries) == ["youtube", "pinterest", "vimeo"])
    }

    @Test func aRowCountsTheChatsThatBelongToItsItems() {
        let entries = [
            entry("a", hoursAgo: 1, session: "s1"), entry("b", hoursAgo: 2, session: "s1"),
            entry("c", hoursAgo: 3, session: "s1"), entry("d", hoursAgo: 4, session: "s2"),
        ]
        let rows = all(list(entries, chats: [chat(["a"]), chat(["b"]), chat(["a", "b", "c"]), chat(["d"])]))
        let session = rows.first { $0.kind == .session(open: false) }
        #expect(session?.answers == 3)
        #expect(session?.children.map(\.answers) == [0, 1, 1])
        #expect(rows.first { $0.id == "youtube:d" }?.answers == 1)
    }

    @Test func aSessionIsOrderedByItsLastActivity() {
        let entries = [
            entry("a", hoursAgo: 40, session: "s1"), entry("b", hoursAgo: 41, session: "s1"),
            entry("c", hoursAgo: 20, session: "s2"),
        ]
        let rows = all(list(entries, chats: [chat(["a", "b"], hoursAgo: 2)]))
        #expect(rows.map(\.id) == [Conversation.id(for: ["youtube:a", "youtube:b"]), "youtube:c"])
        #expect(rows[0].date == now.addingTimeInterval(-2 * 3600))
    }

    @Test func rowsFallIntoDaySectionsNewestFirst() {
        let entries = [
            entry("a", hoursAgo: 1, session: "s1"), entry("b", hoursAgo: 2, session: "s2"),
            entry("c", hoursAgo: 20, session: "s3"), entry("d", hoursAgo: 24 * 3 + 1, session: "s4"),
            entry("e", hoursAgo: 24 * 12, session: "s5"), entry("f", hoursAgo: 24 * 400, session: "s6"),
        ]
        let sections = list(entries)
        #expect(sections.map(\.title) == ["Today", "Yesterday", "Monday", "3 Oct", "10 Sep 2025"])
        #expect(sections[0].rows.map(\.id) == ["youtube:a", "youtube:b"])
    }

    @Test func theThreeOldRoutesMapToThreads() {
        let first = ["youtube:z"]
        #expect(LibraryOpen(legacy: .home, firstThread: first).route == .thread(first))
        #expect(LibraryOpen(legacy: .home, firstThread: nil).route == nil)
        #expect(LibraryOpen(legacy: .video("youtube:a"), firstThread: first).route == .thread(["youtube:a"]))
        #expect(LibraryOpen(legacy: .session(["a", "b"]), firstThread: first).route == .thread(["a", "b"]))
        #expect(LibraryOpen(legacy: .settings, firstThread: first).route == .settings)
        #expect(LibraryOpen(legacy: .welcome, firstThread: first).route == .welcome)
    }

    @Test func showingAChatOrSeveralItemsOpensOnTheAnswer() {
        #expect(LibraryOpen.show(select: ["a"]) == LibraryOpen(route: .thread(["a"]), focus: nil))
        #expect(LibraryOpen.show(select: ["a"], chat: true) == LibraryOpen(route: .thread(["a"]), focus: .answer))
        #expect(LibraryOpen.show(select: ["a", "b"]) == LibraryOpen(route: .thread(["a", "b"]), focus: .answer))
        #expect(LibraryOpen.show(select: []).route == nil)
    }

    @Test func libraryLinksMapLikeTheOldRoutes() {
        func open(_ link: String) -> LibraryOpen? {
            LibraryOpen.link(URL(string: link)!, currentSession: ["a", "b"], firstThread: ["z"])
        }
        #expect(open("nab://library?id=youtube:q") == LibraryOpen(route: .thread(["youtube:q"])))
        #expect(open("nab://library?session=current") == LibraryOpen(route: .thread(["a", "b"]), focus: .answer))
        #expect(open("nab://library") == LibraryOpen(route: nil))
        #expect(
            LibraryOpen.link(URL(string: "nab://library?session=current")!, currentSession: ["a"], firstThread: nil)
                == LibraryOpen(route: .thread(["a"]), focus: .answer))
        #expect(open("nab://settings") == nil)
        #expect(
            LibraryOpen.link(URL(string: "nab://library?session=current")!, currentSession: [], firstThread: ["z"])
                == LibraryOpen(route: .thread(["z"])))
    }

    // MARK: Selection, navigation and status

    private func row(_ ids: [String], kind: ThreadRow.Kind = .item) -> ThreadRow {
        ThreadRow(
            id: Conversation.id(for: ids), entryIDs: ids, kind: kind, children: [], date: now, answers: 0)
    }

    @Test func aPlainClickSelectsOnlyThatRow() {
        var selection = ThreadSelection()
        let order = ["a", "b", "c"]
        selection.apply(.replace, to: "b", order: order)
        selection.apply(.toggle, to: "c", order: order)
        selection.apply(.replace, to: "a", order: order)
        #expect(selection.ids == ["a"])
        #expect(selection.anchor == "a")
    }

    @Test func aCommandClickAddsAndRemovesRowsKeepingListOrder() {
        var selection = ThreadSelection()
        let order = ["a", "b", "c", "d"]
        selection.apply(.replace, to: "c", order: order)
        selection.apply(.toggle, to: "a", order: order)
        #expect(selection.ids == ["a", "c"])
        selection.apply(.toggle, to: "c", order: order)
        #expect(selection.ids == ["a"])
        selection.apply(.toggle, to: "a", order: order)
        #expect(selection.ids == ["a"])
    }

    @Test func aShiftClickSelectsTheRangeFromTheAnchorInBothDirections() {
        var selection = ThreadSelection()
        let order = ["a", "b", "c", "d", "e"]
        selection.apply(.replace, to: "b", order: order)
        selection.apply(.extend, to: "d", order: order)
        #expect(selection.ids == ["b", "c", "d"])
        selection.apply(.extend, to: "a", order: order)
        #expect(selection.ids == ["a", "b"])
        #expect(selection.anchor == "b")
    }

    @Test func aShiftClickWithoutAnAnchorSelectsThatRow() {
        var selection = ThreadSelection()
        selection.apply(.extend, to: "c", order: ["a", "b", "c"])
        #expect(selection.ids == ["c"])
        selection.apply(.replace, to: "zzz", order: ["a", "b", "c"])
        #expect(selection.ids == ["c"])
    }

    @Test func oneSelectedRowOpensItsThreadAndSeveralOpenTheirItems() {
        let session = row(["a", "b"], kind: .session(open: false))
        let rows = [session, row(["a"]), row(["b"]), row(["c"]), row(["d"])]
        var selection = ThreadSelection()
        let order = rows.map(\.id)
        selection.apply(.replace, to: session.id, order: order)
        #expect(selection.route(rows: rows) == .thread(["a", "b"]))
        selection.apply(.toggle, to: row(["d"]).id, order: order)
        #expect(selection.route(rows: rows) == .selection(["a", "b", "d"]))
        selection.apply(.replace, to: row(["c"]).id, order: order)
        selection.apply(.toggle, to: row(["d"]).id, order: order)
        #expect(selection.route(rows: rows) == .selection(["c", "d"]))
        #expect(ThreadSelection().route(rows: rows) == nil)
    }

    @Test func aSessionAndItsOwnItemTogetherAreOneThread() {
        let session = row(["a", "b"], kind: .session(open: false))
        let rows = [session, row(["a"]), row(["b"])]
        var selection = ThreadSelection()
        let order = rows.map(\.id)
        selection.apply(.replace, to: session.id, order: order)
        selection.apply(.toggle, to: row(["a"]).id, order: order)
        #expect(selection.route(rows: rows) == .selection(["a", "b"]))
        #expect(ThreadSelection(ids: [row(["a"]).id, row(["a"]).id]).route(rows: rows) == .thread(["a"]))
    }

    @Test func aRouteMarksTheRowOfItsThread() {
        let session = row(["a", "b"], kind: .session(open: false))
        let rows = [session, row(["a"]), row(["b"]), row(["c"])]
        #expect(ThreadSelection.marked(by: .thread(["b", "a"]), rows: rows) == [session.id])
        #expect(ThreadSelection.marked(by: .thread(["c"]), rows: rows) == [row(["c"]).id])
        #expect(ThreadSelection.marked(by: .thread(["x", "y"]), rows: rows).isEmpty)
        #expect(ThreadSelection.marked(by: .thread(["a", "b", "c"]), rows: rows).isEmpty)
        #expect(
            ThreadSelection.marked(by: .selection(["a", "c"]), rows: rows) == [row(["a"]).id, row(["c"]).id])
        #expect(ThreadSelection.marked(by: .settings, rows: rows).isEmpty)
    }

    @Test func theOpenSessionShowsItsItemsUnlessClosedAndAnotherOnlyWhenOpened() {
        let entries = [
            entry("a", hoursAgo: 1, session: "s1"), entry("b", hoursAgo: 2, session: "s1"),
            entry("c", hoursAgo: 30, session: "s2"), entry("d", hoursAgo: 31, session: "s2"),
        ]
        let sections = list(entries, open: "s1")
        let open = sections[0].rows[0]
        let other = sections[1].rows[0]
        func ids(_ flipped: Set<String>) -> [String] {
            ThreadNavigation.visible(sections, flipped: flipped).map(\.id)
        }
        #expect(ThreadNavigation.isExpanded(open, flipped: []))
        #expect(!ThreadNavigation.isExpanded(other, flipped: []))
        #expect(ids([]) == [open.id, "youtube:b", "youtube:a", other.id])
        #expect(ids([open.id]) == [open.id, other.id])
        #expect(ids([other.id]) == [open.id, "youtube:b", "youtube:a", other.id, "youtube:d", "youtube:c"])
        #expect(!ThreadNavigation.isExpanded(row(["a"]), flipped: []))
    }

    @Test func anArrowKeyStepsOneRowAndStopsAtTheEnds() {
        let order = ["a", "b", "c"]
        #expect(ThreadNavigation.step(from: "a", by: 1, in: order) == "b")
        #expect(ThreadNavigation.step(from: "b", by: -1, in: order) == "a")
        #expect(ThreadNavigation.step(from: "c", by: 1, in: order) == "c")
        #expect(ThreadNavigation.step(from: "a", by: -1, in: order) == "a")
        #expect(ThreadNavigation.step(from: nil, by: 1, in: order) == "a")
        #expect(ThreadNavigation.step(from: nil, by: -1, in: order) == "c")
        #expect(ThreadNavigation.step(from: "gone", by: 1, in: order) == "a")
        #expect(ThreadNavigation.step(from: "a", by: 1, in: []) == nil)
    }

    @Test func afterARemovalTheNextRowIsOpenedElseTheOneAbove() {
        let order = ["a", "b", "c", "d"]
        #expect(ThreadNavigation.neighbor(afterRemoving: ["b"], in: order) == "c")
        #expect(ThreadNavigation.neighbor(afterRemoving: ["b", "c"], in: order) == "d")
        #expect(ThreadNavigation.neighbor(afterRemoving: ["c", "d"], in: order) == "b")
        #expect(ThreadNavigation.neighbor(afterRemoving: ["a", "b", "c", "d"], in: order) == nil)
        #expect(ThreadNavigation.neighbor(afterRemoving: ["zzz"], in: order) == nil)
    }

    @Test func aRowSaysItsMostPressingStateFirst() {
        func status(
            reading: Int = 0, failed: Int = 0, writing: Bool = false, unseen: Bool = false, answers: Int = 0,
            summary: Bool = false
        ) -> ThreadStatus {
            ThreadStatus.resolve(
                reading: reading, failed: failed, writing: writing, unseen: unseen, answers: answers,
                summaryOnly: summary)
        }
        #expect(status(reading: 1, failed: 1, writing: true, unseen: true, answers: 2) == .reading)
        #expect(status(failed: 1, writing: true, unseen: true, answers: 2) == .failed(1))
        #expect(status(writing: true, unseen: true, answers: 2) == .writing)
        #expect(status(unseen: true, answers: 2) == .unseen)
        #expect(status(answers: 2) == .answers(2, summary: false))
        #expect(status() == .none)
    }

    @Test func statusLabelsNameTheStateInWords() {
        #expect(ThreadStatus.reading.label == "Reading…")
        #expect(ThreadStatus.failed(1).label == "Couldn't read")
        #expect(ThreadStatus.failed(3).label == "3 couldn't be read")
        #expect(ThreadStatus.writing.label == "Writing")
        #expect(ThreadStatus.unseen.label == "New answer")
        #expect(ThreadStatus.answers(1, summary: true).label == "Summary")
        #expect(ThreadStatus.answers(1, summary: false).label == "1 answer")
        #expect(ThreadStatus.answers(4, summary: true).label == "4 answers")
        #expect(ThreadStatus.none.label == nil)
    }

    @Test func aDrawerInANarrowWindowTakesTheSidebarsRoom() {
        #expect(LibraryLayout.sidebarShown(wanted: true, width: 1000, drawerOpen: false))
        #expect(!LibraryLayout.sidebarShown(wanted: true, width: 1179, drawerOpen: true))
        #expect(LibraryLayout.sidebarShown(wanted: true, width: 1180, drawerOpen: true))
        #expect(!LibraryLayout.sidebarShown(wanted: false, width: 1600, drawerOpen: false))
    }

    // MARK: Thread page

    @Test func aRecordWithAnAnswerOpensOnTheAnswer() {
        #expect(ThreadModeRule.opening(count: 1, isMedia: false, hasAnswer: true, focus: nil) == .answer)
        #expect(ThreadModeRule.opening(count: 1, isMedia: true, hasAnswer: true, focus: nil) == .answer)
    }

    @Test func aRecordWithoutAnAnswerOpensOnItself() {
        #expect(ThreadModeRule.opening(count: 1, isMedia: false, hasAnswer: false, focus: nil) == .transcript)
    }

    @Test func aPhotoOrClipWithoutAnAnswerOpensOnItsPhotos() {
        #expect(ThreadModeRule.opening(count: 1, isMedia: true, hasAnswer: false, focus: nil) == .photos)
    }

    @Test func aFocusDecidesTheModeOfOneRecord() {
        #expect(
            ThreadModeRule.opening(count: 1, isMedia: false, hasAnswer: true, focus: .transcript(at: 754))
                == .transcript)
        #expect(
            ThreadModeRule.opening(count: 1, isMedia: false, hasAnswer: true, focus: .transcript(at: nil))
                == .transcript)
        #expect(ThreadModeRule.opening(count: 1, isMedia: false, hasAnswer: false, focus: .answer) == .answer)
        #expect(ThreadModeRule.opening(count: 1, isMedia: true, hasAnswer: true, focus: .transcript(at: 3)) == .photos)
    }

    @Test func severalRecordsAlwaysOpenOnTheAnswerAndKeepTheTranscriptInTheDrawer() {
        for focus in [nil, .answer, .transcript(at: 12), .transcript(at: nil)] as [ThreadFocus?] {
            for answered in [true, false] {
                #expect(ThreadModeRule.opening(count: 3, isMedia: false, hasAnswer: answered, focus: focus) == .answer)
            }
        }
        #expect(ThreadModeRule.choices(count: 3, isMedia: false).isEmpty)
        #expect(ThreadModeRule.momentOpensDrawer(count: 3, mode: .answer))
        #expect(ThreadModeRule.momentOpensDrawer(count: 3, mode: .transcript))
    }

    @Test func theHeaderOffersTheAnswerAndTheRecordItself() {
        #expect(ThreadModeRule.choices(count: 1, isMedia: false) == [.answer, .transcript])
        #expect(ThreadModeRule.choices(count: 1, isMedia: true) == [.answer, .photos])
        #expect(ThreadMode.allCases.map(\.title) == ["Answer", "Transcript", "Photos"])
    }

    @Test func aMomentScrollsTheTranscriptButOpensTheDrawerBesideTheAnswer() {
        #expect(!ThreadModeRule.momentOpensDrawer(count: 1, mode: .transcript))
        #expect(ThreadModeRule.momentOpensDrawer(count: 1, mode: .answer))
    }

    @Test func theButtonToTheAnswerStartsASummaryWhenThereIsNone() {
        #expect(ThreadModeRule.answerButton(hasAnswer: false) == "Summarize")
        #expect(ThreadModeRule.answerButton(hasAnswer: true) == "Open answer")
    }

    @Test func aPageNamesItsThread() {
        func title(_ count: Int, open: Bool = false, session: Bool = false, question: String? = nil) -> String {
            ThreadText.title(
                count: count, itemTitle: "Learn Python", isOpenSession: open, isSession: session,
                firstQuestion: question, counted: "3 videos")
        }
        #expect(title(1) == "Learn Python")
        #expect(title(3, open: true) == "This session")
        #expect(title(3, session: true) == "Session · 3 items")
        #expect(title(3, question: "Which tools?") == "Which tools?")
        #expect(title(3) == "3 videos")
    }

    @Test func theScopeMenuSaysItOpensAnotherChat() {
        #expect(ThreadText.onlyRow(title: "Learn Python") == "Only Learn Python · opens its own chat")
        #expect(ThreadText.allRow(count: 3) == "All 3 · opens the shared chat")
    }

    @Test func theSelectionPageCountsWhatItAsksAbout() {
        #expect(ThreadText.selected(1) == "1 item selected")
        #expect(ThreadText.selected(2) == "2 items selected")
        #expect(ThreadText.askAbout(ready: 2) == "Ask about 2")
    }

    @Test func aRecordListsTheChatsAcrossIt() {
        let alone = chat(["a"], hoursAgo: 1)
        let early = chat(["a", "b"], hoursAgo: 5)
        let late = chat(["a", "b", "c"], hoursAgo: 2)
        let other = chat(["b", "c"], hoursAgo: 1)
        let empty = chat(["a", "c"], hoursAgo: 0, empty: true)
        let found = ThreadText.chats(mentioning: "youtube:a", in: [alone, early, late, other, empty])
        #expect(found.map(\.id) == [late.id, early.id])
        #expect(ThreadText.inChats(found.count) == "In 2 chats")
        #expect(ThreadText.inChats(1) == "In 1 chat")
    }
}
