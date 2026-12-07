import Foundation
import Testing

@testable import NabCore

@Suite struct PreviewRowTests {
    private func chat(_ ids: [String], question: String?) -> ChatPreview {
        var chat = Conversation(entryIDs: ids)
        if let question { chat.messages.append(ChatMessage(role: .user, text: question)) }
        chat.messages.append(ChatMessage(role: .assistant, text: "An answer."))
        return ChatPreview(chat)
    }

    @Test func oneRecordShowsOneThumbnail() {
        #expect(PreviewRow.thumbnailIDs(["a"]) == ["a"])
        #expect(PreviewRow.thumbnailIDs([]).isEmpty)
    }

    @Test func manyRecordsShowTheFirstTwoInOrder() {
        #expect(PreviewRow.thumbnailIDs(["a", "b", "c", "d"]) == ["a", "b"])
        #expect(PreviewRow.thumbnailIDs(["b", "a"]) == ["b", "a"])
    }

    @Test func recordsThatAreGoneAreSkipped() {
        #expect(PreviewRow.thumbnailIDs(["a", "b", "c"], exists: { $0 != "a" }) == ["b", "c"])
    }

    @Test func aQuestionIsItsOwnTitle() {
        #expect(PreviewRow.title(of: chat(["a"], question: "Why is the sky blue?")) == "Why is the sky blue?")
    }

    @Test func aSummaryChatIsTitledSummary() {
        var chat = Conversation(entryIDs: ["a", "b"])
        chat.messages = [
            ChatMessage(role: .user, text: "Summarize", isSummaryRequest: true),
            ChatMessage(role: .assistant, text: "Done."),
        ]
        #expect(PreviewRow.title(of: ChatPreview(chat)) == "Summary")
    }

    @Test func aQuestionAboutSummariesIsNotASummary() {
        #expect(
            PreviewRow.title(of: chat(["a"], question: "Summary of the third part?")) == "Summary of the third part?")
    }

    @Test func recordNameCountsTheRest() {
        #expect(PreviewRow.recordName(firstName: "Learn Python", count: 1, counted: "1 video") == "Learn Python")
        #expect(PreviewRow.recordName(firstName: "Learn Python", count: 3, counted: "3 videos") == "Learn Python +2")
        #expect(PreviewRow.recordName(firstName: "  ", count: 3, counted: "3 videos") == "3 videos")
        #expect(PreviewRow.recordName(firstName: nil, count: 1, counted: "1 video") == "1 video")
    }

    @Test func secondLineNamesTheRecordAndWhen() {
        #expect(PreviewRow.secondLine(name: "Learn Python", when: "5 min. ago") == "Learn Python · 5 min. ago")
        #expect(PreviewRow.secondLine(name: "Learn Python", when: nil, status: "Writing") == "Writing · Learn Python")
        #expect(
            PreviewRow.secondLine(name: "Learn Python", when: "now", status: "Failed") == "Failed · Learn Python · now")
    }
}
