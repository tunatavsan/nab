import NabCore
import Testing

@Suite("Browser tab script")
struct BrowserTabTests {
    private let id = "dQw4w9WgXcQ"
    private let script = "(function(){return 'x'})()"

    private func source(_ javascript: String, family: BrowserFamily = .chromium) -> String? {
        BrowserTabScript.source(
            bundleID: family == .safari ? "com.apple.Safari" : "net.imput.helium", family: family, videoID: id,
            javascript: javascript)
    }

    @Test func invalidInputsProduceNoScript() {
        #expect(
            BrowserTabScript.source(
                bundleID: "com.google.Chrome", family: .chromium, videoID: "x\" & (do shell script \"id\")",
                javascript: script) == nil)
        #expect(
            BrowserTabScript.source(bundleID: "a\" b", family: .chromium, videoID: id, javascript: script) == nil)
    }

    @Test func aPageScriptThatCouldLeaveItsQuotesIsRefused() {
        for bad in ["alert(\"x\")", "a\\b", "a\nb", "caf\u{E9}", ""] { #expect(source(bad) == nil, "\(bad)") }
    }

    @Test func itRunsInTheTabShowingTheVideoAndLeavesTheTabWhereItIs() throws {
        let text = try #require(source(script))
        #expect(text.contains("youtu.be/\(id)"))
        #expect(text.contains("v=\(id)"))
        #expect(text.contains("execute t javascript \"\(script)\""))
        // Two video ids can differ by case alone, and AppleScript ignores case unless told not to.
        #expect(text.contains("considering case\nset shown to "))
        #expect(text.contains("end considering\nif shown then"))
        // A tab that timed out or closed is not a browser that refuses scripts.
        #expect(text.contains("if n is -1712 or n is -1728 then return \"unanswered\""))
        #expect(text.contains(BrowserTabScript.Outcome.scriptDenied.rawValue))
        #expect(text.contains(BrowserTabScript.Outcome.noTab.rawValue))
        for raising in ["activate", "set index", "set active tab", "set current tab", "set URL"] {
            #expect(!text.contains(raising), "\(raising)")
        }
    }

    @Test func safariUsesItsOwnVocabulary() throws {
        #expect(try #require(source(script, family: .safari)).contains("do JavaScript \"\(script)\" in t"))
    }

    @Test func aPageAnswerIsNeverMistakenForAnOutcome() {
        #expect(BrowserTabScript.answer(from: "answer:no-tab") == .value("no-tab"))
        #expect(BrowserTabScript.answer(from: "answer:") == .value(""))
        #expect(BrowserTabScript.answer(from: "no-tab") == .noTab)
        #expect(BrowserTabScript.answer(from: "script-denied") == .scriptDenied)
        #expect(BrowserTabScript.answer(from: "unanswered") == .failed)
        #expect(BrowserTabScript.answer(from: nil) == .failed)
        #expect(BrowserTabScript.answer(from: "anything else") == .failed)
    }
}
