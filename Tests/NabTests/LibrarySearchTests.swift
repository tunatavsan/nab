import Foundation
import Testing

@testable import NabCore

@Suite("Library search")
struct LibrarySearchTests {
    private func video(_ id: String, _ title: String, author: String? = nil, lines: [(Double, String)] = []) -> Entry {
        var e = Entry(id: "youtube:\(id)", url: URL(string: "https://youtu.be/\(id)")!)
        e.capture = Capture(
            source: .youtube, sourceID: id, url: e.url, title: title, author: author,
            transcript: Transcript(
                languageCode: "en", languageName: nil, isGenerated: false,
                segments: lines.map { Segment(start: $0.0, duration: 3, text: $0.1) }))
        return e
    }

    @Test func highlightMarksEveryMatchIgnoringCaseAndDiacritics() {
        let parts = LibrarySearch.highlight("Python ve PYTHON, İstanbul", terms: ["python", "istanbul"])
        #expect(parts.filter(\.isMatch).map(\.text) == ["Python", "PYTHON", "İstanbul"])
        #expect(parts.map(\.text).joined() == "Python ve PYTHON, İstanbul")
    }

    @Test func highlightMergesOverlaps() {
        let parts = LibrarySearch.highlight("pythonic", terms: ["pyth", "thon"])
        #expect(parts == [HighlightPart(text: "python", isMatch: true), HighlightPart(text: "ic", isMatch: false)])
    }

    @Test func everyTermMustMatch() {
        #expect(LibrarySearch.matches("Learn Python fast", terms: ["python", "learn"]))
        #expect(!LibrarySearch.matches("Learn Python fast", terms: ["python", "swift"]))
        #expect(!LibrarySearch.matches("anything", terms: []))
    }

    @Test func titleMatchesRankAboveAuthorMatches() {
        let entries = [
            video("a", "Cooking", author: "Python Guy"), video("b", "Learn Python"), video("c", "Other"),
        ]
        let result = LibrarySearch.search("python", entries: entries, chats: [])
        #expect(result.videos.map(\.entryID) == ["youtube:b", "youtube:a"])
        #expect(result.videos[0].title.contains { $0.isMatch })
    }

    @Test func videoLimit() {
        let entries = (0..<20).map { video("v\($0)", "Python \($0)") }
        #expect(LibrarySearch.search("python", entries: entries, chats: []).videos.count == LibrarySearch.maxVideos)
    }

    @Test func transcriptHitsLimitedPerVideoAndInAll() {
        let lines = (0..<10).map { (Double($0) * 60, "python line \($0)") }
        let entries = (0..<6).map { video("v\($0)", "Video \($0)", lines: lines) }
        let result = LibrarySearch.search("python", entries: entries, chats: [])
        #expect(result.transcripts.count == LibrarySearch.maxTranscriptHits)
        #expect(result.transcriptTotal == 60)
        for entry in entries {
            #expect(result.transcripts.filter { $0.entryID == entry.id }.count <= LibrarySearch.maxPerVideo)
        }
        #expect(result.transcripts[0].seconds == 0)
    }

    @Test func closeLinesCountOnce() {
        let e = video("a", "Video", lines: [(10, "python one"), (14, "python two"), (60, "python three")])
        let result = LibrarySearch.search("python", entries: [e], chats: [])
        #expect(result.transcripts.map(\.seconds) == [10, 60])
    }

    @Test func chatsMatchTheirTitle() {
        var c = Conversation(entryIDs: ["youtube:a"])
        c.messages = [
            ChatMessage(role: .user, text: "Python mu Swift mi?"), ChatMessage(role: .assistant, text: "Swift."),
        ]
        var other = Conversation(entryIDs: ["youtube:b"])
        other.messages = [ChatMessage(role: .user, text: "Nothing"), ChatMessage(role: .assistant, text: "x")]
        let result = LibrarySearch.search("python", entries: [video("a", "A"), video("b", "B")], chats: [c, other])
        #expect(result.chats.map(\.id) == ["youtube:a"])
    }

    private func chat(_ id: String, question: String, answer: String, at date: Date = .now) -> Conversation {
        var c = Conversation(entryIDs: [id])
        c.messages = [ChatMessage(role: .user, text: question), ChatMessage(role: .assistant, text: answer)]
        c.updatedAt = date
        return c
    }

    @Test func aWordInAnAnswerFindsTheChatAndReturnsThePassage() {
        let long =
            String(repeating: "Opening remarks about nothing in particular. ", count: 6)
            + "The **gradient descent** step shrinks as the loss flattens out. "
            + String(repeating: "More filler closes the answer. ", count: 6)
        let c = chat("youtube:a", question: "Explain training", answer: long)
        let other = chat("youtube:b", question: "Something else", answer: "Nothing relevant here.")
        let result = LibrarySearch.search(
            "gradient flattens", entries: [video("a", "A"), video("b", "B")], chats: [c, other])
        #expect(result.chats.map(\.id) == ["youtube:a"])
        let passage = result.chats[0].passage ?? []
        #expect(passage.filter(\.isMatch).map(\.text) == ["gradient", "flattens"])
        let text = passage.map(\.text).joined()
        #expect(text.contains("gradient descent step shrinks"))
        #expect(!text.contains("**"))
        #expect(text.hasPrefix("…") && text.hasSuffix("…"))
        #expect(text.count < long.count / 2)
    }

    @Test func aTitleMatchOutranksAnAnswerMatchAndCarriesNoPassage() {
        let byAnswer = chat("youtube:a", question: "Other topic", answer: "Python is mentioned here.")
        let byTitle = chat("youtube:b", question: "Python question", answer: "Fine.")
        let result = LibrarySearch.search(
            "python", entries: [video("a", "A"), video("b", "B")], chats: [byAnswer, byTitle])
        #expect(result.chats.map(\.id) == ["youtube:b", "youtube:a"])
        #expect(result.chats[0].passage == nil)
        #expect(result.chats[1].passage != nil)
    }

    @Test func showAllCountsAndExpandsAGroupInPlace() {
        let entries = (0..<20).map { video("v\($0)", "Python \($0)") }
        let closed = LibrarySearch.search("python", entries: entries, chats: [])
        #expect(closed.videos.count == LibrarySearch.maxVideos)
        #expect(closed.videoTotal == 20)
        #expect(closed.showAllLabel(.videos) == "Show all 20")
        #expect(closed.showAllLabel(.chats) == nil)
        let open = LibrarySearch.search("python", entries: entries, previews: [], expanded: [.videos])
        #expect(open.videos.count == 20)
        #expect(open.showAllLabel(.videos) == nil)
    }

    @Test func showAllOnTranscriptLinesCountsEveryLineAndLiftsTheLimits() {
        let lines = (0..<10).map { (Double($0) * 60, "python line \($0)") }
        let entries = (0..<6).map { video("v\($0)", "Video \($0)", lines: lines) }
        let closed = LibrarySearch.search("python", entries: entries, chats: [])
        #expect(closed.showAllLabel(.transcripts) == "Show all 60")
        let open = LibrarySearch.search("python", entries: entries, previews: [], expanded: [.transcripts])
        #expect(open.transcripts.count == 60)
        #expect(open.showAllLabel(.transcripts) == nil)
    }

    @Test func manyChatsStopAtTheLimitUntilShowAll() {
        let chats = (0..<9).map { chat("youtube:c\($0)", question: "Python \($0)", answer: "x") }
        let result = LibrarySearch.search("python", entries: [], chats: chats)
        #expect(result.chats.count == LibrarySearch.maxChats)
        #expect(result.showAllLabel(.chats) == "Show all 9")
    }

    @Test func emptyQueryListsRecents() {
        let entries = (0..<10).map { video("v\($0)", "T\($0)") }
        let result = LibrarySearch.search("  ", entries: entries, chats: [])
        #expect(result.videos.count == LibrarySearch.maxVideos)
        #expect(result.transcripts.isEmpty)
        #expect(LibrarySearch.search("zzz", entries: entries, chats: []).isEmpty)
    }
}

@Suite("Library search: descriptions and drags")
struct PinDescriptionTests {
    private func pin(_ id: String, title: String, summary: String?, saved: [String] = []) -> Capture {
        Capture(
            source: .youtube, sourceID: id, url: URL(string: "https://example.com/\(id)")!, title: title,
            summary: summary,
            media: saved.map {
                Media(kind: .image, url: URL(string: "https://example.com/\($0)")!, savedPath: "/tmp/\($0)")
            })
    }

    @Test func aDescriptionWordFindsTheItemBelowTitleMatches() {
        var described = Entry(id: "a", url: URL(string: "https://example.com/a")!)
        described.capture = pin("a", title: "Pin one", summary: "Hand-thrown ceramic mug")
        var titled = Entry(id: "b", url: URL(string: "https://example.com/b")!)
        titled.capture = pin("b", title: "Ceramic shelf", summary: nil)
        let result = LibrarySearch.search("ceramic", entries: [described, titled], chats: [])
        #expect(result.videos.map(\.entryID) == ["b", "a"])
        #expect(LibrarySearch.search("walnut", entries: [described, titled], chats: []).videos.isEmpty)
    }

    @Test func aDragCarriesWhatCopyCarriesAndStopsWhenAFileIsGone() {
        let photo = pin("p", title: "Photo", summary: nil, saved: ["one.png", "two.png"])
        #expect(DragPayload.resolve(photo, size: { _ in 1 }) == CopyPayload.single(photo))
        guard case .files(let files)? = DragPayload.resolve(photo, size: { _ in 1 }) else {
            Issue.record("expected files")
            return
        }
        #expect(files.count == 2)
        #expect(DragPayload.resolve(photo, size: { $0.hasSuffix("one.png") ? 1 : nil }) == nil)
        let text = pin("t", title: "Text", summary: nil)
        guard case .text? = DragPayload.resolve(text, size: { _ in nil }) else {
            Issue.record("expected text")
            return
        }
    }
}
