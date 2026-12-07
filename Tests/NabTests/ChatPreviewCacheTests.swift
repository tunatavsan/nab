import Foundation
import NabCore
import Testing

@Suite("Chat preview cache")
struct ChatPreviewCacheTests {
    private func chat(_ id: String, answer: String = "Hello [1:05]") -> Conversation {
        var chat = Conversation(entryIDs: [id])
        chat.messages = [ChatMessage(role: .user, text: "What is it?"), ChatMessage(role: .assistant, text: answer)]
        return chat
    }

    @Test func buildsOncePerUnchangedChat() {
        let cache = ChatPreviewCache()
        let a = chat("a")
        let first = cache.preview(for: a, titleOf: { _ in "A" })
        let second = cache.preview(for: a, titleOf: { _ in "A" })
        #expect(first == second)
        #expect(cache.builds == 1)
        _ = cache.previews(for: [a, chat("b")], titleOf: { _ in "A" })
        #expect(cache.builds == 2)
    }

    @Test func rebuildsWhenTheChatChanges() {
        let cache = ChatPreviewCache()
        var a = chat("a")
        _ = cache.preview(for: a, titleOf: { _ in nil })
        a.messages.append(ChatMessage(role: .user, text: "And then?"))
        _ = cache.preview(for: a, titleOf: { _ in nil })
        #expect(cache.builds == 2)
        a.updatedAt = a.updatedAt.addingTimeInterval(5)
        let refreshed = cache.preview(for: a, titleOf: { _ in nil })
        #expect(cache.builds == 3)
        #expect(refreshed.updatedAt == a.updatedAt)
    }

    @Test func rebuildsWhenTheVideoTitleBehindASummaryChanges() {
        let cache = ChatPreviewCache()
        var a = Conversation(entryIDs: ["a"])
        a.messages = [
            ChatMessage(role: .user, text: "Summarize", isSummaryRequest: true),
            ChatMessage(role: .assistant, text: "x"),
        ]
        #expect(cache.preview(for: a, titleOf: { _ in "Old" }).title == "Summary · Old")
        #expect(cache.preview(for: a, titleOf: { _ in "New" }).title == "Summary · New")
        #expect(cache.builds == 2)
    }

    @Test func rebuildsWhenTheFirstRecordNameOfSeveralChanges() {
        let cache = ChatPreviewCache()
        var a = Conversation(entryIDs: ["a", "b"])
        a.messages = [
            ChatMessage(role: .user, text: "Summarize", isSummaryRequest: true),
            ChatMessage(role: .assistant, text: "x"),
        ]
        #expect(cache.preview(for: a, titleOf: { $0 == "a" ? "Old" : "Z" }).title == "Summary · Old +1")
        #expect(cache.preview(for: a, titleOf: { $0 == "a" ? "New" : "Z" }).title == "Summary · New +1")
    }

    @Test func searchAndHomeShareTheCachedPreviews() {
        let cache = ChatPreviewCache()
        let chats = (0..<5).map { chat("v\($0)") }
        let previews = cache.previews(for: chats, titleOf: { _ in nil })
        _ = LibrarySearch.search("what", entries: [], previews: previews)
        _ = cache.previews(for: chats, titleOf: { _ in nil })
        #expect(cache.builds == 5)
    }

    private func twoPartChat(_ ids: [String], question: String = "Why?", answer: String = "Because.") -> Conversation {
        var c = Conversation(entryIDs: ids.map { "youtube:\($0)" })
        c.messages = [
            ChatMessage(role: .user, text: question), ChatMessage(role: .assistant, text: answer, model: "Sonnet 5.5"),
        ]
        return c
    }

    @Test func previewTitleExcerptAndCites() {
        let c = twoPartChat(
            ["a", "b"], question: "Animasyon neden takılıyor?",
            answer: "Kaynak **ana** iş parçacığı [2 · 6:12] ve [0:45].")
        let p = ChatPreview(c)
        #expect(p.title == "Animasyon neden takılıyor?")
        #expect(p.excerpt == "Kaynak ana iş parçacığı ve .")
        #expect(p.cites.map(\.label) == ["2 · 6:12", "0:45"])
        #expect(p.messageCount == 2)
        #expect(p.model == "Sonnet 5.5")
    }

    @Test func summaryChatTitle() {
        var c = Conversation(entryIDs: ["youtube:a", "youtube:b", "youtube:c"])
        c.messages = [
            ChatMessage(role: .user, text: "long prompt", isSummaryRequest: true),
            ChatMessage(role: .assistant, text: "ok"),
        ]
        #expect(ChatPreview(c).title == "Summary of 3 videos")
        #expect(
            ChatPreview(c, tallyOf: { _ in Tally(videos: 1, photos: 2) }).title == "Summary of 1 video and 2 photos")
        var one = Conversation(entryIDs: ["youtube:a"])
        one.messages = c.messages
        #expect(ChatPreview(one, titleOf: { _ in "Learn Python" }).title == "Summary · Learn Python")
    }

    @Test func aSummaryTitleIsBuiltFromTheRecordNames() {
        var c = Conversation(entryIDs: ["youtube:a", "youtube:b", "youtube:c"])
        c.messages = [
            ChatMessage(role: .user, text: "long prompt", isSummaryRequest: true),
            ChatMessage(role: .assistant, text: "ok"),
        ]
        let names = ["youtube:a": "Learn Python", "youtube:b": "Other"]
        #expect(ChatPreview(c, titleOf: { names[$0] }).title == "Summary · Learn Python +2")
        // The first record has no name yet: the count stands in.
        #expect(ChatPreview(c, titleOf: { $0 == "youtube:a" ? nil : "x" }).title == "Summary of 3 videos")
        var other = c
        other.entryIDs = ["youtube:b", "youtube:a"]
        #expect(ChatPreview(other, titleOf: { names[$0] }).title == "Summary · Other +1")
    }
}
