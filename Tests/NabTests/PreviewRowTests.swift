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
        let one = PreviewRow.recordName(firstName: "Learn Python", count: 1, counted: "1 video")
        #expect(one.name == "Learn Python" && one.more == 0)
        let three = PreviewRow.recordName(firstName: "Learn Python", count: 3, counted: "3 videos")
        #expect(three.name == "Learn Python" && three.more == 2)
        let blank = PreviewRow.recordName(firstName: "  ", count: 3, counted: "3 videos")
        #expect(blank.name == "3 videos" && blank.more == 0)
        let unnamed = PreviewRow.recordName(firstName: nil, count: 1, counted: "1 video")
        #expect(unnamed.name == "1 video" && unnamed.more == 0)
    }

    @Test func secondLineNamesTheRecordAndWhen() {
        #expect(PreviewRow.secondLine(name: "Learn Python", when: "5 min. ago").text == "Learn Python · 5 min. ago")
        #expect(PreviewRow.secondLine(name: "Learn Python", more: 2, when: "now").text == "Learn Python +2 · now")
        #expect(
            PreviewRow.secondLine(name: "Learn Python", when: nil, status: "Writing").text == "Writing · Learn Python")
        #expect(
            PreviewRow.secondLine(name: "Learn Python", when: "now", status: "Failed").text
                == "Failed · Learn Python · now")
    }

    /// The row cuts the head short, never the tail: a long first name cannot hide "+2" or when.
    @Test func theCountAndTheTimeAreNeverInThePartThatIsCutShort() {
        let line = PreviewRow.secondLine(
            name: "Learn Python - Full Course for Beginners [Tutorial]", more: 2, when: "1 min. ago", status: "Writing")
        #expect(line.head == "Writing · Learn Python - Full Course for Beginners [Tutorial]")
        #expect(line.tail == " +2 · 1 min. ago")
        #expect(PreviewRow.secondLine(name: "Learn Python", when: nil).tail.isEmpty)
    }
}
