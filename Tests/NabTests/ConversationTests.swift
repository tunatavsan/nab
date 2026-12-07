import Foundation
import NabAI
import NabCore
import Testing

@Suite("Conversations")
struct ConversationTests {
    @Test func citationsBecomeLinks() {
        let linked = Citation.link(
            "Starts at [1:05], again at [2 12:40] and [1:02:03–1:03:00]; keep [link](https://x.y) and [note].")
        #expect(linked.contains("[1:05](nab-cite://t/0/65)"))
        #expect(linked.contains("[2 · 12:40](nab-cite://t/2/760)"))
        #expect(linked.contains("[1:02:03–1:03:00](nab-cite://t/0/3723)"))
        #expect(linked.contains("[link](https://x.y)"))
        #expect(linked.contains("[note]"))
        #expect(Citation(url: URL(string: "nab-cite://t/2/760")!) == Citation(video: 2, seconds: 760))
        #expect(Citation(url: URL(string: "nab://t/2/760")!) == nil)
    }

    @Test func citationsFromOutsideURLsRejectHostileSeconds() {
        for tail in ["inf", "-inf", "nan", "1e400", "-5", "90000", "1e18"] {
            #expect(Citation(url: URL(string: "nab-cite://t/1/\(tail)")!) == nil, "\(tail)")
        }
        #expect(Citation(url: URL(string: "nab-cite://t/1/86400")!) == Citation(video: 1, seconds: 86_400))
        #expect(Citation(video: nil, seconds: .infinity).url.absoluteString == "nab-cite://t/0/0")
        #expect(Citation(video: nil, seconds: .nan).url.absoluteString == "nab-cite://t/0/0")
    }

    @Test func failedTurnsAreNotSentBack() {
        var chat = Conversation(entryIDs: ["youtube:a"])
        chat.messages = [
            ChatMessage(role: .user, text: "q1"), ChatMessage(role: .assistant, text: "a1"),
            ChatMessage(role: .user, text: "q2"), ChatMessage(role: .assistant, text: "HTTP 500", failed: true),
            ChatMessage(role: .user, text: "q3"),
        ]
        #expect(chat.sendable.map(\.text) == ["q1", "a1", "q3"])
        #expect(Conversation.id(for: ["b", "a"]) == Conversation.id(for: ["a", "b"]))
    }

    @Test func allConversationsListsSavedChatsNewestFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nab-tests-\(UUID().uuidString)/Library")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = LibraryStore(folder: folder)
        #expect(await store.allConversations().isEmpty)
        var older = Conversation(entryIDs: ["youtube:aaaaaaaaaaa"])
        older.updatedAt = Date(timeIntervalSince1970: 1_000)
        var newer = Conversation(entryIDs: ["youtube:bbbbbbbbbbb", "youtube:ccccccccccc"])
        newer.updatedAt = Date(timeIntervalSince1970: 2_000)
        try await store.save(older)
        try await store.save(newer)
        #expect(await store.allConversations().map(\.id) == [newer.id, older.id])
    }

    // MARK: Stopped answers (A-10)

    @Test func aStoppedAnswerRoundTripsBothWays() throws {
        var answer = ChatMessage(role: .assistant, text: "half an ans")
        answer.stopped = true
        let data = try JSONEncoder().encode(answer)
        #expect(try JSONDecoder().decode(ChatMessage.self, from: data).stopped == true)

        // A file written before the field existed opens, and a finished answer does not write the key.
        let finished = try JSONEncoder().encode(ChatMessage(role: .assistant, text: "done"))
        #expect(!String(decoding: finished, as: UTF8.self).contains("stopped"))
        #expect(try JSONDecoder().decode(ChatMessage.self, from: finished).stopped == nil)

        // A version that does not know the field opens a file that has it.
        struct OldMessage: Codable {
            var id: UUID
            var role: ChatMessage.Role
            var text: String
            var date: Date
            var model: String?
            var isSummaryRequest: Bool
            var failed: Bool
        }
        #expect(try JSONDecoder().decode(OldMessage.self, from: data).text == "half an ans")
    }

    @Test func aSavedPartialAnswerIsMarkedStoppedAndTheFinishedOneIsNot() {
        var chat = Conversation(entryIDs: ["a"])
        let answer = ChatMessage(role: .assistant, text: "")
        chat.messages = [ChatMessage(role: .user, text: "q"), answer]
        let partial = chat.writing(answer: answer.id, text: "so far")
        #expect(partial.messages.last?.text == "so far")
        #expect(partial.messages.last?.stopped == true)
        #expect(partial.messages.first?.stopped == nil)
        #expect(chat.messages.last?.stopped == nil)
    }

    @Test func aStoppedAnswerWithNoTextIsNotSentBack() {
        var chat = Conversation(entryIDs: ["a"])
        let answer = ChatMessage(role: .assistant, text: "")
        chat.messages = [ChatMessage(role: .user, text: "q"), answer]
        #expect(chat.writing(answer: answer.id, text: "").sendable.isEmpty)
        #expect(chat.writing(answer: answer.id, text: "some").sendable.count == 2)
    }

    // MARK: Fixed numbers (A-11)

    private func capture(_ id: String) -> Capture {
        Capture(
            source: .youtube, sourceID: id, url: URL(string: "https://youtu.be/\(id)")!, title: "Talk \(id)")
    }

    @Test func aRecordThatCannotBeReadKeepsItsNumber() {
        let ids = ["a", "b", "c"]
        let numbered = PackNumbering.numbered(ids) { $0 == "b" ? nil : capture($0) }
        #expect(numbered.map(\.number) == [1, 3])
        let pack = ChatContext.pack(numbered.map { (number: $0.number, capture: $0.item) })
        #expect(pack.contains("Index:\n1. Talk a\n3. Talk c\n"))
        #expect(pack.contains("sources=\"2\""))
    }

    @Test func aNumberFollowsTheChatsOrderNotTheLibrarys() {
        let ids = ["c", "a", "b"]
        let first = PackNumbering.numbered(ids) { capture($0) }
        // The library lists the records in another order later; the chat's numbers do not move.
        let library = ["b", "c", "a"]
        let again = PackNumbering.numbered(ids) { id in library.contains(id) ? capture(id) : nil }
        #expect(first.map(\.number) == again.map(\.number))
        #expect(first.map(\.item.sourceID) == ["c", "a", "b"])
    }

    @Test func aCitedNumberResolvesInTheSameOrder() {
        let ids = ["a", "b", "c"]
        func resolve(_ video: Int?) -> String? {
            PackNumbering.entryID(forVideo: video, in: ids) { $0 != "b" }
        }
        #expect(resolve(nil) == "a")
        #expect(resolve(3) == "c")
        #expect(resolve(2) == nil)
        #expect(resolve(4) == nil)
        #expect(resolve(0) == nil)
    }

    @Test func aSingleVideoPacksWithoutAnIndexUnlessItsNumberIsNotOne() {
        let one = ChatContext.pack([(number: 1, capture: capture("a"))])
        #expect(!one.contains("Index:"))
        let moved = ChatContext.pack([(number: 2, capture: capture("b"))])
        #expect(moved.contains("Index:\n2. Talk b\n"))
    }

    @Test func chipLabelKeepsTheTimeOnOneLine() {
        #expect(ChipRules.label("2 · 12:40") == "2\u{00A0}·\u{00A0}12:40")
        #expect(ChipRules.label("1:05") == "1:05")
    }

    @Test func chipAccessibilityNamesTheMomentForOneVideoAndForSeveral() {
        #expect(ChipRules.accessibilityLabel(Citation(video: nil, seconds: 760)) == "Play from 12 minutes 40 seconds")
        #expect(
            ChipRules.accessibilityLabel(Citation(video: 2, seconds: 760))
                == "Play from 12 minutes 40 seconds, source 2")
        #expect(
            ChipRules.accessibilityLabel(Citation(video: nil, seconds: 3723))
                == "Play from 1 hour 2 minutes 3 seconds")
        #expect(ChipRules.accessibilityLabel(Citation(video: nil, seconds: 60)) == "Play from 1 minute")
        #expect(ChipRules.accessibilityLabel(Citation(video: 3, seconds: 0)) == "Play from 0 seconds, source 3")
    }

    @Test func chipStateFollowsPressThenOpenThenHover() {
        #expect(ChipRules.state(hovered: false, pressed: false, active: false) == .rest)
        #expect(ChipRules.state(hovered: true, pressed: false, active: false) == .hover)
        #expect(ChipRules.state(hovered: true, pressed: false, active: true) == .active)
        #expect(ChipRules.state(hovered: true, pressed: true, active: true) == .pressed)
    }

    @Test func chipLookTableMatchesTheDesign() {
        let rest = ChipRules.look(.rest)
        #expect(rest.fill == .wash && rest.ink == .accentInk && !rest.inset && rest.glyphOpacity == 0.6)
        let hover = ChipRules.look(.hover)
        #expect(hover.fill == .soft && hover.inset && hover.glyphOpacity == 1 && hover.scale == 1.04 && hover.lift == 1)
        let pressed = ChipRules.look(.pressed)
        #expect(pressed.fill == .accentPressed && pressed.ink == .onAccent && pressed.scale == 0.97)
        let active = ChipRules.look(.active)
        #expect(active.fill == .accent && active.ink == .onAccent && active.glyph == .playing)
        #expect(ChipRules.look(.rest, focused: true).focusRing)
        #expect(!ChipRules.look(.rest).focusRing)
    }

    @Test func reduceMotionRemovesLiftAndGrowthButKeepsColors() {
        let hover = ChipRules.look(.hover, reduceMotion: true)
        #expect(hover.scale == 1 && hover.lift == 0 && hover.fill == .soft)
        #expect(ChipRules.look(.pressed, reduceMotion: true).scale == 1)
    }

    @Test func aButtonChipReachesTheMinimumTargetWithoutGrowingItsFace() {
        #expect(ChipRules.minTarget == 28)
        #expect(ChipRules.targetInset(face: 20) == 4)
        #expect(ChipRules.targetInset(face: 28) == 0)
        #expect(ChipRules.targetInset(face: 40) == 0)
    }

    @Test func aButtonChipSaysWhatItPlaysAndShowsFocus() {
        #expect(ChipRules.playHelp(760) == "Play from 12:40")
        #expect(ChipRules.playHelp(3723) == "Play from 1:02:03")
        #expect(ChipRules.look(.active, focused: true).focusRing)
        #expect(ChipRules.look(.hover, focused: true, reduceMotion: true).focusRing)
    }
}
