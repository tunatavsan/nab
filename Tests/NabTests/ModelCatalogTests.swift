import Foundation
import Testing

@testable import NabAI

@Suite("Model catalog: families, newest, resolve, menu, migration")
struct ModelCatalogTests {
    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: n * 86_400) }

    @Test func familiesComeFromAnthropicAndOpenRouterIDs() {
        #expect(ModelCatalog.family(of: "claude-opus-4-1-20250805") == "opus")
        #expect(ModelCatalog.family(of: "claude-sonnet-4-5") == "sonnet")
        #expect(ModelCatalog.family(of: "claude-3-5-haiku-20241022") == "haiku")
        #expect(ModelCatalog.family(of: "anthropic/claude-sonnet-4.5") == "sonnet")
        #expect(ModelCatalog.family(of: "anthropic/claude-3.7-sonnet") == "sonnet")
        #expect(ModelCatalog.family(of: "anthropic/claude-3.7-sonnet:thinking") == "sonnet")
        #expect(ModelCatalog.family(of: "claude-2.1") == nil)
        #expect(ModelCatalog.family(of: "gpt-4o") == nil)
        #expect(ModelCatalog.family(of: "openai/gpt-4o") == nil)
    }

    @Test func aVariantIsNeverAFamilysNewest() {
        let models = [
            ModelInfo(id: "anthropic/claude-sonnet-4.5", created: day(10)),
            ModelInfo(id: "anthropic/claude-sonnet-4.6:thinking", created: day(20)),
        ]
        let sonnet = ModelCatalog.families(in: models, kind: .openRouter).first { $0.name == "sonnet" }
        #expect(sonnet?.newest?.id == "anthropic/claude-sonnet-4.5")
    }

    @Test func claudeCodeTakesEveryValueAsItIs() {
        for value in ["opus", "opusplan", "sonnet[1m]", "claude-sonnet-4-5"] {
            #expect(ModelCatalog.resolve(value, kind: .claudeCLI, models: []) == .alias(value))
        }
        #expect(ModelCatalog.selection(stored: "sonnet[1m]", kind: .claudeCLI) == .pinned("sonnet[1m]"))
        #expect(ModelCatalog.selection(stored: "opus", kind: .claudeCLI) == .family("opus"))
        #expect(ModelCatalog.selection(stored: "opus", kind: .ollama) == .pinned("opus"))
        #expect(ModelCatalog.selection(stored: " ", kind: .codexCLI) == .standard)
    }

    @Test func newestIsTheLatestDateThenTheHighestVersion() {
        let dated = [
            ModelInfo(id: "claude-opus-4-1-20250805", created: day(1)),
            ModelInfo(id: "claude-opus-4-20250514", created: day(3)),
        ]
        #expect(ModelCatalog.families(in: dated, kind: .anthropic).first?.newest?.id == "claude-opus-4-20250514")
        let undated = [
            ModelInfo(id: "claude-opus-5-9"), ModelInfo(id: "claude-opus-5-10"), ModelInfo(id: "claude-opus-5-2"),
        ]
        #expect(ModelCatalog.families(in: undated, kind: .anthropic).first?.newest?.id == "claude-opus-5-10")
        let tie = [
            ModelInfo(id: "claude-haiku-4-5-20251001", created: day(5)),
            ModelInfo(id: "claude-haiku-4-5", created: day(5)),
        ]
        #expect(ModelCatalog.families(in: tie, kind: .anthropic).first?.newest?.id == "claude-haiku-4-5")
    }

    @Test func aFamilyTheSeedDoesNotKnowStillShows() {
        let models = [
            ModelInfo(id: "claude-sonnet-4-5", created: day(1)), ModelInfo(id: "claude-nova-1", created: day(9)),
        ]
        #expect(ModelCatalog.families(in: models, kind: .anthropic).map(\.name) == ["sonnet", "nova"])
        let menu = ModelCatalog.menu(kind: .anthropic, models: models, stored: "nova", lastResolved: [:])
        #expect(menu.newest.map(\.title) == ["Sonnet", "Nova"])
        #expect(menu.newest.last?.note == "now 1" && menu.newest.last?.selected == true)
        #expect(ModelCatalog.resolve("nova", kind: .anthropic, models: models) == .id("claude-nova-1"))
    }

    @Test func resolveHasFiveOutcomes() {
        let models = [ModelInfo(id: "claude-opus-4-1-20250805")]
        #expect(ModelCatalog.resolve("", kind: .claudeCLI, models: []) == .flagless)
        #expect(ModelCatalog.resolve("opus", kind: .claudeCLI, models: []) == .alias("opus"))
        #expect(ModelCatalog.resolve("opus", kind: .anthropic, models: models) == .id("claude-opus-4-1-20250805"))
        #expect(ModelCatalog.resolve("claude-x-1", kind: .anthropic, models: models) == .id("claude-x-1"))
        #expect(ModelCatalog.resolve("opus", kind: .ollama, models: []) == .id("opus"))
        #expect(ModelCatalog.resolve("fable", kind: .anthropic, models: models) == .unknownFamily("fable"))
        #expect(ModelCatalog.resolve("opus", kind: .openRouter, models: []) == .needsList)
    }

    @Test func eachProviderGetsItsOwnMenu() {
        let cli = ModelCatalog.menu(
            kind: .claudeCLI, models: [], stored: "opus", lastResolved: ["opus": "claude-opus-4-1-20250805"])
        #expect(cli.newest.map(\.id) == ["fable", "opus", "sonnet", "haiku"])
        #expect(cli.newest[1].note == "now 4.1" && cli.newest[0].note == nil)
        #expect(cli.standard?.title == "Default" && cli.versions.isEmpty && cli.title == "Opus")
        let plan = ModelCatalog.menu(kind: .claudeCLI, models: [], stored: "opusplan", lastResolved: [:])
        #expect(plan.other.selected && plan.other.note == "opusplan" && plan.title == "opusplan")
        #expect(!plan.newest.contains { $0.selected })

        let codex = ModelCatalog.menu(kind: .codexCLI, models: [], stored: "", lastResolved: [:])
        #expect(codex.newest.isEmpty && codex.versions.isEmpty && codex.standard?.selected == true)

        let listed = [
            ModelInfo(id: "anthropic/claude-sonnet-4.5", name: "Claude Sonnet 4.5", created: day(2)),
            ModelInfo(id: "openai/gpt-5", name: "GPT-5", created: day(3)),
        ]
        let router = ModelCatalog.menu(kind: .openRouter, models: listed, stored: "openai/gpt-5", lastResolved: [:])
        #expect(router.newest.map(\.id) == ["sonnet"] && router.newest[0].note == "now 4.5")
        #expect(router.versions.map(\.id) == ["openai/gpt-5", "anthropic/claude-sonnet-4.5"])
        #expect(router.versions[0].selected && router.title == "GPT-5" && router.standard == nil)

        let local = ModelCatalog.menu(
            kind: .ollama, models: [ModelInfo(id: "qwen3"), ModelInfo(id: "llama3")], stored: "", lastResolved: [:])
        #expect(local.newest.isEmpty && local.versions.map(\.id) == ["qwen3", "llama3"])
        #expect(local.title == "Choose a model" && !local.other.selected)

        let gone = ModelCatalog.menu(kind: .ollama, models: [ModelInfo(id: "qwen3")], stored: "old", lastResolved: [:])
        #expect(gone.versions.last?.id == "old" && gone.versions.last?.note == "unavailable")
    }

    @Test func oldFixedIDsBecomeFamiliesOnce() {
        let old: [ProviderKind: String] = [
            .claudeCLI: "claude-opus-5-5", .anthropic: "claude-fable-5-1",
            .openRouter: "anthropic/claude-sonnet-5-5", .ollama: "claude-haiku-5-5", .openAI: "gpt-5",
        ]
        let new = ModelCatalog.migrate(old)
        #expect(new[.claudeCLI] == "opus" && new[.anthropic] == "fable" && new[.openRouter] == "sonnet")
        #expect(new[.ollama] == "claude-haiku-5-5" && new[.openAI] == "gpt-5")
        #expect(ModelCatalog.migrated("claude-haiku-5-5", kind: .anthropic) == "haiku")
        #expect(ModelCatalog.migrated("anthropic/claude-opus-5-5", kind: .anthropic) == nil)
        #expect(ModelCatalog.migrated("claude-opus-5-5", kind: .openRouter) == nil)
        #expect(ModelCatalog.migrated("claude-opus-4-1", kind: .claudeCLI) == nil)
        #expect(ModelCatalog.migrate(new) == new)
    }

    @Test func openAIMenuLeavesOutModelsThatDoNotChat() {
        let ids = ["gpt-4o", "text-embedding-3", "gpt-5", "gpt-4o-realtime-preview", "whisper-1", "gpt-4o-mini"]
        let menu = ModelCatalog.menu(
            kind: .openAI, models: ids.map { ModelInfo(id: $0) }, stored: "", lastResolved: [:])
        #expect(menu.versions.map(\.id) == ["gpt-4o", "gpt-5", "gpt-4o-mini"])
        #expect(menu.newest.isEmpty && menu.standard == nil)
    }

    @Test func aStoredValueIsTrimmedBeforeItPicksARow() {
        let family = ModelCatalog.menu(kind: .claudeCLI, models: [], stored: " sonnet ", lastResolved: [:])
        #expect(family.newest.first { $0.selected }?.id == "sonnet" && !family.other.selected)
        let typed = ModelCatalog.menu(kind: .claudeCLI, models: [], stored: " my-model ", lastResolved: [:])
        #expect(typed.other.selected && typed.other.id == "my-model" && typed.title == "my-model")
        #expect(
            ModelCatalog.menu(kind: .claudeCLI, models: [], stored: "", lastResolved: [:]).standard?.selected == true)
    }

    @Test func aProviderStartsFromItsOwnStoredModel() {
        // The chooser starts from `models[kind] ?? defaultModel`, so a provider nobody chose a model for is on opus
        // (Anthropic) or on nothing, never on another provider's value.
        var settings = AISettings()
        settings.models[.ollama] = "qwen3"
        #expect((settings.models[.ollama] ?? ProviderKind.ollama.defaultModel) == "qwen3")
        #expect((settings.models[.anthropic] ?? ProviderKind.anthropic.defaultModel) == "opus")
        #expect((settings.models[.claudeCLI] ?? ProviderKind.claudeCLI.defaultModel).isEmpty)
    }

    @Test func aProviderIsSetUpWhenItCanAnswer() {
        var settings = AISettings()
        #expect(ModelCatalog.isSetUp(.claudeCLI, settings: settings, hasKey: false))
        settings.commands[.codexCLI] = "  "
        #expect(!ModelCatalog.isSetUp(.codexCLI, settings: settings, hasKey: false))
        for kind in [ProviderKind.anthropic, .openAI, .openRouter] {
            #expect(!ModelCatalog.isSetUp(kind, settings: settings, hasKey: false))
            #expect(ModelCatalog.isSetUp(kind, settings: settings, hasKey: true))
        }
        #expect(ModelCatalog.isSetUp(.ollama, settings: settings, hasKey: false))
        #expect(ModelCatalog.isSetUp(.lmStudio, settings: settings, hasKey: false))
        #expect(!ModelCatalog.isSetUp(.custom, settings: settings, hasKey: true))
        settings.baseURLs[.custom] = "http://localhost:8080/v1"
        #expect(ModelCatalog.isSetUp(.custom, settings: settings, hasKey: false))
    }
}
