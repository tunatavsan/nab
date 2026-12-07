import Foundation
import Testing

@testable import NabAI

@Suite("AI settings")
struct SettingsTests {
    @Test func promptsAreWrittenInTheChosenLanguage() {
        var settings = AISettings()
        settings.language = "Turkish"
        #expect(settings.resolvedSummaryPrompt.hasPrefix("Summarize in Turkish."))
        #expect(settings.resolvedSystemPrompt.contains("Write in Turkish."))
        #expect(AISettings.languages.contains { $0.name == "Turkish" && $0.native == "Türkçe" })
        #expect(AISettings.languages.map(\.name) == AISettings.languages.map(\.name).sorted())
    }

    @Test func onlyWhatDiffersFromTheDefaultsIsStored() throws {
        var settings = AISettings()
        settings.language = "Turkish"
        settings.command = settings.kind.defaultCommand
        let json = try #require(String(data: JSONEncoder().encode(settings), encoding: .utf8))
        #expect(!json.contains("systemPrompt") && !json.contains("summaryPrompt") && !json.contains("claude -p"))
        let back = try JSONDecoder().decode(AISettings.self, from: Data(json.utf8))
        #expect(back.language == "Turkish" && back.systemPrompt == AISettings.defaultSystemPrompt)
    }

    @Test func theDefaultPromptAnswersFromTitleAndDescriptionWhereThereIsNoTranscript() {
        #expect(AISettings.defaultSystemPrompt.contains("A photo or a clip has no transcript"))
        // The line before this build's default is still recognised as "the default", so it follows the new one.
        #expect(AISettings.previousSystemPrompts.contains { !$0.contains("no transcript") })
        #expect(!AISettings.defaultSummaryPrompt.contains("no transcript"))
    }

    @Test func storedOldDefaultsFollowNewOnes() throws {
        let old = try #require(AISettings.previousSystemPrompts.first)
        let oldCodex = try #require(AISettings.previousCommands.first { $0.hasPrefix("codex") })
        let stored: [String: Any] = [
            "kind": "codexCLI", "language": "German", "systemPrompt": old,
            // Dictionaries keyed by an enum are stored as [key, value, ...] arrays.
            "summaryPrompt": "Three bullets only.", "commands": ["codexCLI", oldCodex],
        ]
        let settings = try JSONDecoder().decode(AISettings.self, from: JSONSerialization.data(withJSONObject: stored))
        #expect(settings.systemPrompt == AISettings.defaultSystemPrompt)
        #expect(settings.command == ProviderKind.codexCLI.defaultCommand)
        #expect(settings.command.contains("--sandbox read-only"))
        #expect(settings.summaryPrompt == "Three bullets only.")
        #expect(settings.language == "German")
    }

    @Test func aStoredCopyOfTheOldClaudeCommandMovesToSafeModeAndAnEditedOneStays() throws {
        let old = try #require(
            AISettings.previousCommands.first { $0.hasPrefix("claude") && $0.contains("NAB_EFFORT") })
        #expect(!old.contains("--safe-mode"))
        let edited = old + " --append-system-prompt mine"
        for (stored, expected) in [(old, ProviderKind.claudeCLI.defaultCommand), (edited, edited)] {
            let json: [String: Any] = ["kind": "claudeCLI", "language": "English", "commands": ["claudeCLI", stored]]
            let settings = try JSONDecoder().decode(AISettings.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(settings.command == expected)
        }
    }

    @Test func oneUnreadableValueDoesNotResetTheRest() throws {
        let stored: [String: Any] = [
            "kind": "someProviderFromTheFuture", "language": "German", "summaryPrompt": "Three bullets only.",
            "models": ["lmStudio", "m1", "someProviderFromTheFuture", "m2"],
            "commands": ["claudeCLI", 7], "baseURLs": ["ollama", "http://h:1/v1"],
        ]
        let settings = try JSONDecoder().decode(AISettings.self, from: JSONSerialization.data(withJSONObject: stored))
        #expect(settings.kind == .claudeCLI)
        #expect(settings.models == [.lmStudio: "m1"])
        #expect(settings.commands.isEmpty)
        #expect(settings.baseURLs == [.ollama: "http://h:1/v1"])
        #expect(settings.language == "German" && settings.summaryPrompt == "Three bullets only.")
    }

    @Test func commandLineProvidersRunWithoutTools() {
        #expect(ProviderKind.claudeCLI.defaultCommand.contains(#"--tools """#))
        #expect(ProviderKind.codexCLI.defaultCommand.contains("--sandbox read-only"))
    }

    @Test func testBuildsCanUseTheirOwnKeychainService() {
        #expect(Keychain.service(in: [:]) == "dev.tavsan.nab")
        #expect(Keychain.service(in: ["NAB_KEYCHAIN_SERVICE": ""]) == "dev.tavsan.nab")
        #expect(Keychain.service(in: ["NAB_KEYCHAIN_SERVICE": "dev.tavsan.nab.shot-A"]) == "dev.tavsan.nab.shot-A")
    }

    @Test func theFirstRunLineSaysWhatIsTrue() {
        var settings = AISettings()
        settings.kind = .claudeCLI
        func line(saved: Bool = true, problem: String? = nil, cli: CLIState?) -> AIStartLine {
            .make(saved: saved, settings: settings, problem: problem, cli: cli)
        }
        #expect(line(saved: false, cli: .ready(version: nil, method: nil)) == .choose)
        #expect(line(cli: nil) == .checking("Claude Code"))
        #expect(line(cli: .notInstalled).text == "Claude Code is not installed")
        #expect(line(cli: .signedOut).text == "Claude Code is not signed in")
        #expect(!line(cli: .notInstalled).isReady)
        let ready = line(cli: .ready(version: "2.1", method: nil))
        #expect(ready == .ready(provider: "Claude Code", model: "") && ready.isReady)
        #expect(
            line(problem: "Set the command in Settings.", cli: .ready(version: nil, method: nil)).text.hasPrefix(
                "AI not set up"))
        // A provider that is not a CLI needs no CLI check.
        settings.kind = .anthropic
        settings.model = "opus"
        #expect(line(cli: nil).text == "AI ready · Anthropic API · Opus")
    }

    @Test func anUndoOfferLapsesAfterEightSeconds() {
        let start = Date(timeIntervalSince1970: 1_000)
        let offer = UndoOffer(previous: "old text", at: start)
        #expect(UndoOffer<String>.window == 8)
        #expect(offer.isLive(at: start.addingTimeInterval(7.9)))
        #expect(!offer.isLive(at: start.addingTimeInterval(8)))
        #expect(offer.previous == "old text")
        #expect(offer != UndoOffer(previous: "old text", at: start))
    }
}
