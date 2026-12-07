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
}
