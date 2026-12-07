import AppKit
import NabAI
import NabCore
import SwiftUI

/// The AI section: the providers, then the card of the one being looked at: its connection (key, address or CLI
/// guide), the model, effort, language, a test and the advanced settings. Looking at a provider changes nothing; a
/// "Use" button inside the card makes it the active one (S-19).
struct SettingsAICard: View {
    @Bindable var assistant: Assistant
    @State private var key = ""
    /// The provider the key field belongs to. It trails `shown` until the typed key is saved.
    @State private var keyKind = ProviderKind.claudeCLI
    @State private var keyError: String?
    @FocusState private var keyFocused: Bool
    @State private var test = TestState.idle
    @State private var cliStates: [ProviderKind: CLIState] = [:]
    @State private var servers: [ProviderKind: ProviderStatus] = [:]
    @State private var showMore = false
    @State private var showAdvanced = false
    /// The provider whose card shows; nil follows the active one.
    @State private var viewing: ProviderKind?
    @State private var commandUndo: UndoOffer<String>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum TestState: Equatable {
        case idle, running
        case passed(String)
        case failed(String)
    }

    /// The active provider.
    private var kind: ProviderKind { assistant.settings.kind }
    /// The provider whose card shows.
    private var shown: ProviderKind { viewing ?? kind }
    private var store: ModelStore { assistant.modelStore }

    /// The pop-ups and fields on the right of a row share this width.
    private static let fieldWidth: CGFloat = 260

    var body: some View {
        SettingsSection(title: "AI", footnote: "Used for summaries, session chats and the floating window.") {
            providerGroup
            SettingsGroup {
                useRow
                if shown.isCLI {
                    CLIGuide(kind: shown, command: command(of: shown)) { cliStates[shown] = $0 }
                        .settingsRowFrame()
                }
                if shown.usesKey { keyRow }
                if shown == .custom || shown.isLocalServer { serverRow }
                modelRow
                effortRow
                languageRow
                testRow
                if hasAdvanced { advancedHeader }
                if hasAdvanced, showAdvanced { advanced }
            }
        }
        .onAppear {
            keyKind = shown
            key = assistant.key(for: shown)
        }
        .onChange(of: kind) { _, _ in viewing = nil }
        .onChange(of: shown) { _, new in
            guard new != keyKind else { return }
            // The field still holds the previous provider's key. If it cannot be saved, stay on that provider
            // with the error showing, rather than dropping what the user typed.
            guard saveKey() else {
                viewing = keyKind
                return
            }
            keyKind = new
            key = assistant.key(for: new)
            keyError = nil
            test = .idle
            commandUndo = nil
        }
        .onChange(of: assistant.settings.model) { _, _ in test = .idle }
        .onChange(of: assistant.settings.effort) { _, _ in test = .idle }
        .onChange(of: keyFocused) { _, focused in
            if !focused { saveKey() }
        }
        .onChange(of: stateLine, initial: true) { _, line in UIProbe.state("settings ai", line) }
        .onChange(of: statusLine, initial: true) { _, line in UIProbe.state("settings status", line) }
        .onDisappear { saveKey() }
        .undoExpires($commandUndo)
        .task(id: probeID) { await probe() }
    }

    // MARK: Debug state log

    private var stateLine: String {
        var rows = ["use"]
        if shown.isCLI { rows.append("cli") }
        if shown.usesKey { rows.append("key") }
        if shown == .custom || shown.isLocalServer { rows.append("server") }
        rows += ["model", shown.effortLevels.isEmpty ? "no-effort" : "effort", "language", "test"]
        return " shown=\(shown.rawValue) active=\(kind.rawValue) rows=[\(rows.joined(separator: ","))]"
            + " modelEnabled=\(connectionReady)"
    }

    private var statusLine: String {
        " [" + ProviderKind.allCases.map { "\($0.rawValue)=\(status(of: $0).label)" }.joined(separator: ", ") + "]"
    }

    // MARK: Providers

    private var moreExpanded: Bool { showMore || ProviderKind.more.contains(shown) }

    private var providerGroup: some View {
        SettingsGroup {
            ForEach(ProviderKind.common, id: \.self) { row($0) }
            moreRow
            if moreExpanded {
                ForEach(ProviderKind.more, id: \.self) { row($0) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Provider")
    }

    private func row(_ provider: ProviderKind) -> some View {
        let on = provider == shown
        let status = status(of: provider)
        return Button {
            // Looking only: nothing is saved and no model is written until "Use" (S-19).
            viewing = provider
        } label: {
            HStack(spacing: Space.m) {
                RadioMark(on: on)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(provider.shortTitle).font(Typeface.body).foregroundStyle(Palette.ink)
                    Text(provider.blurb).font(Typeface.meta).foregroundStyle(Palette.inkTertiary).lineLimit(1)
                }
                Spacer(minLength: Space.s)
                Text(status.label)
                    .font(Typeface.meta)
                    .foregroundStyle(status.isPositive ? Palette.accentInk : Palette.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .trailing)
            }
            .settingsRowFrame(tall: true)
        }
        .buttonStyle(SettingsRowStyle())
        .accessibilityLabel("\(provider.shortTitle), \(provider.blurb), \(status.label)")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private var moreRow: some View {
        Button {
            withAnimation(Motion.resolved(Motion.settle, reduceMotion: reduceMotion)) { showMore.toggle() }
        } label: {
            HStack(spacing: Space.s) {
                Text("More providers").font(Typeface.body).foregroundStyle(Palette.inkSecondary)
                if !moreExpanded {
                    Text("OpenRouter, LM Studio or your own server").font(Typeface.meta)
                        .foregroundStyle(Palette.inkTertiary).lineLimit(1)
                }
                Spacer(minLength: Space.s)
                Image(systemName: "chevron.right").font(Typeface.iconMicro).foregroundStyle(Palette.inkSecondary)
                    .rotationEffect(.degrees(moreExpanded ? 90 : 0))
            }
            .settingsRowFrame()
            .padding(.leading, 28)
        }
        .buttonStyle(SettingsRowStyle())
        .accessibilityLabel(moreExpanded ? "Fewer providers" : "More providers")
    }

    private func status(of provider: ProviderKind) -> ProviderStatus {
        switch provider {
        case .anthropic, .openAI, .openRouter:
            return .fetched(
                saved: !assistant.key(for: provider).isEmpty, fetch: store.state(provider),
                count: store.models(provider).count)
        case .custom:
            let url = assistant.settings.baseURLs[.custom] ?? ""
            guard !url.isEmpty else { return .address("") }
            let fetched = ProviderStatus.fetched(
                saved: true, fetch: store.state(.custom), count: store.models(.custom).count)
            return fetched == .keySaved || fetched == .checking ? .address(url) : fetched
        case .claudeCLI, .codexCLI:
            return cliStates[provider].map(ProviderStatus.cli) ?? .checking
        case .ollama, .lmStudio:
            return servers[provider] ?? .checking
        }
    }

    /// What `provider` runs; its program is what the guide and the row look for (S-15).
    private func command(of provider: ProviderKind) -> String {
        assistant.settings.commands[provider] ?? provider.defaultCommand
    }

    // MARK: Use

    private var useRow: some View {
        let active = shown == kind
        return SettingsRow(
            title: shown.shortTitle,
            detail: active ? "Answers come from this one." : "Not in use. Looking at it changes nothing."
        ) {
            if active {
                HStack(spacing: Space.xs) {
                    Image(systemName: "checkmark").font(Typeface.iconSmall)
                    Text("In use").font(Typeface.label)
                }
                .foregroundStyle(Palette.accentInk)
                .accessibilityElement(children: .combine)
            } else {
                NabButton("Use \(shown.shortTitle)", kind: .primary) {
                    assistant.settings.kind = shown
                    UIProbe.log("settings use kind=\(shown.rawValue)")
                }
            }
        }
    }

    // MARK: Key and server

    private var hasStoredKey: Bool { !assistant.key(for: shown).isEmpty }

    private var keyRow: some View {
        SettingsRow(title: "API key") {
            if let keyError {
                SettingsDetail(text: keyError, isError: true).textSelection(.enabled)
            } else {
                SettingsDetail(text: "Stored in your keychain")
            }
        } control: {
            HStack(spacing: Space.s) {
                SecureField(
                    "API key", text: $key, prompt: Text(shown == .custom ? "Optional" : "Paste your key")
                )
                .labelsHidden()
                .font(Typeface.body)
                .settingsField(focus: $keyFocused)
                .onSubmit { saveKey() }
                .frame(width: Self.fieldWidth)
                .accessibilityLabel("\(shown.shortTitle) API key")
                if hasStoredKey { NabButton("Remove key", kind: .ghost, action: removeKey) }
            }
        }
    }

    private var serverRow: some View {
        SettingsRow(title: "Server address") {
            serverField
        }
    }

    private var serverField: some View {
        TextField(
            "Server address",
            text: Binding(
                get: { assistant.settings.baseURLs[shown] ?? shown.defaultBaseURL },
                set: { assistant.settings.baseURLs[shown] = $0 }),
            prompt: Text(shown.defaultBaseURL)
        )
        .labelsHidden()
        .font(Typeface.code)
        .settingsField()
        .frame(width: Self.fieldWidth)
        .accessibilityLabel("Server address")
    }

    // MARK: Model

    /// The model is chosen once the connection is ready (S-18): a provider that needs a key or an address waits for it.
    private var connectionReady: Bool {
        ModelCatalog.isSetUp(shown, settings: assistant.settings, hasKey: hasStoredKey)
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { assistant.settings.models[shown] ?? shown.defaultModel },
            set: { assistant.settings.models[shown] = $0 })
    }

    private var ignoresModel: Bool { shown.isCLI && !command(of: shown).contains("NAB_MODEL") }

    private var modelRow: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SettingsRowText(title: "Model") {
                SettingsDetail(
                    text: ignoresModel
                        ? "Your custom command ignores the model."
                        : connectionReady ? "" : "Set up the connection above to choose a model.")
            }
            ModelPicker(
                assistant: assistant, kind: shown, model: modelBinding, surface: .settings, style: .grid,
                enabled: connectionReady)
        }
        .settingsRowFrame()
    }

    private var effortBinding: Binding<String> {
        Binding(
            get: { assistant.settings.efforts[shown] ?? "" },
            set: { assistant.settings.efforts[shown] = $0.isEmpty ? nil : $0 })
    }

    @ViewBuilder private var effortRow: some View {
        if shown.effortLevels.isEmpty {
            // The API providers take no effort setting yet (S-20); say so instead of leaving the row out.
            SettingsDetail(text: "This provider has no effort setting.").settingsRowFrame()
        } else {
            SettingsRow(
                title: "Effort",
                detail: shown.isCLI && !command(of: shown).contains("NAB_EFFORT")
                    ? "Your custom command ignores effort." : nil
            ) {
                Menu {
                    Picker("Effort", selection: effortBinding) {
                        Text("Default").tag("")
                        ForEach(shown.effortLevels, id: \.self) { Text(EffortMenu.name($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(effortBinding.wrappedValue.isEmpty ? "Default" : EffortMenu.name(effortBinding.wrappedValue))
                }
                .controlSize(.regular)
                .fixedSize()
                .help("How much the model thinks before it answers")
                .accessibilityLabel("Effort")
            }
        }
    }

    // MARK: Language, test, advanced

    private var languageRow: some View {
        SettingsRow(title: "Answer in") {
            Menu {
                ForEach(languageOptions, id: \.name) { language in
                    Button {
                        assistant.settings.language = language.name
                    } label: {
                        let title =
                            language.native == language.name ? language.name : "\(language.native) — \(language.name)"
                        if language.name == assistant.settings.language {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            } label: {
                Text(assistant.settings.language)
            }
            .controlSize(.regular)
            .fixedSize()
            .accessibilityLabel("Answer in \(assistant.settings.language)")
        }
    }

    private var languageOptions: [(name: String, native: String)] {
        let current = assistant.settings.language
        let all = AISettings.languages
        return all.contains { $0.name == current } ? all : all + [(current, current)]
    }

    private var testRow: some View {
        SettingsRow(title: "Test", hasDetail: true) {
            testStatus.font(Typeface.meta).fixedSize(horizontal: false, vertical: true)
        } control: {
            NabButton("Test", action: runTest).disabled(test == .running)
        }
    }

    @ViewBuilder private var testStatus: some View {
        switch test {
        case .idle:
            Text("Not tested yet").foregroundStyle(Palette.inkTertiary)
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Testing…").foregroundStyle(Palette.inkSecondary)
            }
        case .passed(let detail):
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(Typeface.iconSmall)
                Text(detail)
            }
            .foregroundStyle(Palette.ok)
        case .failed(let detail):
            Text(detail).foregroundStyle(Palette.error).lineLimit(4).textSelection(.enabled)
        }
    }

    private var advancedHeader: some View {
        Button {
            withAnimation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion)) { showAdvanced.toggle() }
        } label: {
            HStack(spacing: Space.m) {
                Text("Advanced").font(Typeface.body).foregroundStyle(Palette.ink)
                Spacer(minLength: Space.s)
                Image(systemName: "chevron.right").font(Typeface.iconMicro).foregroundStyle(Palette.inkSecondary)
                    .rotationEffect(.degrees(showAdvanced ? 90 : 0))
            }
            .settingsRowFrame()
        }
        .buttonStyle(SettingsRowStyle())
        .accessibilityLabel(showAdvanced ? "Hide advanced settings" : "Show advanced settings")
    }

    /// A CLI has its command, the key providers their address; a local server has neither to show.
    private var hasAdvanced: Bool { !shown.isLocalServer }

    @ViewBuilder private var advanced: some View {
        if shown.isCLI {
            let value = command(of: shown)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Command").font(Typeface.body).foregroundStyle(Palette.ink)
                    Spacer()
                    if let commandUndo {
                        NabButton("Undo", kind: .ghost) {
                            assistant.settings.commands[shown] = commandUndo.previous
                            self.commandUndo = nil
                        }
                    } else if value != shown.defaultCommand {
                        NabButton("Reset", kind: .ghost) {
                            commandUndo = UndoOffer(previous: value)
                            assistant.settings.commands[shown] = shown.defaultCommand
                        }
                    }
                }
                TextField(
                    "Command",
                    text: Binding(
                        get: { command(of: shown) }, set: { assistant.settings.commands[shown] = $0 }),
                    axis: .vertical
                )
                .labelsHidden()
                .font(Typeface.code)
                .lineLimit(2...6)
                .settingsField()
                .accessibilityLabel("Command")
                Text(
                    shown == .claudeCLI
                        ? "Runs in your login shell from an empty folder. The prompt arrives on stdin; $NAB_SYSTEM, $NAB_MODEL and $NAB_EFFORT carry the system prompt, model and effort."
                        : "Runs in your login shell. The system prompt and question arrive together on stdin; $NAB_MODEL and $NAB_EFFORT carry the model and effort."
                )
                .font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
            }
            .settingsRowFrame()
        } else if shown != .custom {
            serverRow
        } else {
            SettingsDetail(text: "Any server that speaks the OpenAI chat completions API.").settingsRowFrame()
        }
    }

    // MARK: Behavior

    /// Writes the typed key to the keychain; called on submit, blur, provider change, Test and disappear
    /// rather than per keystroke. Returns false when the keychain refused it. An emptied field does not delete the
    /// key: it shows the stored one again, and "Remove key" is the way to delete (S-19).
    @discardableResult
    private func saveKey() -> Bool {
        guard keyKind.usesKey else { return true }
        let stored = assistant.key(for: keyKind)
        guard key != stored else { return true }
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            key = stored
            return true
        }
        do {
            try assistant.setKey(key, for: keyKind)
            keyError = nil
            test = .idle
            return true
        } catch {
            keyError = error.localizedDescription
            NSLog("Nab: \(keyKind.title) key not saved: \(error.localizedDescription)")
            return false
        }
    }

    private func removeKey() {
        do {
            try assistant.setKey("", for: keyKind)
            key = ""
            keyError = nil
            test = .idle
        } catch {
            keyError = error.localizedDescription
        }
    }

    /// Changes whenever something a status depends on changes.
    private var probeID: String {
        let probed = [ProviderKind.claudeCLI, .codexCLI, .ollama, .lmStudio]
        return probed.map {
            "\($0.rawValue)=\(assistant.settings.commands[$0] ?? "")|\(assistant.settings.baseURLs[$0] ?? "")"
        }
        .joined(separator: ";")
    }

    private func probe() async {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let settings = assistant.settings
        await withTaskGroup(of: (ProviderKind, CLIState?, Bool).self) { group in
            for provider in [ProviderKind.claudeCLI, .codexCLI] {
                let command = settings.commands[provider] ?? provider.defaultCommand
                group.addTask { (provider, await CLIStatus.check(provider, command: command), false) }
            }
            for provider in [ProviderKind.ollama, .lmStudio] {
                let url = settings.baseURLs[provider] ?? provider.defaultBaseURL
                group.addTask { (provider, nil, await ProviderProbe.serverRunning(baseURL: url)) }
            }
            for await (provider, cli, running) in group {
                if let cli {
                    cliStates[provider] = cli
                } else {
                    servers[provider] = .server(running: running)
                }
            }
        }
    }

    /// The client for the provider whose card shows, so Test tries what is on screen.
    private var shownClient: AIClient {
        var settings = assistant.settings
        settings.kind = shown
        let key = shown.usesKey ? assistant.key(for: shown) : nil
        return AIClient(settings: settings, apiKey: key, models: store.source(for: settings, apiKey: key))
    }

    private func runTest() {
        // Clicking a button does not take focus from the key field, so the key is saved here.
        guard saveKey() else {
            test = .failed(keyError ?? "The key could not be saved.")
            return
        }
        let client = shownClient
        if let problem = client.problem {
            test = .failed(problem)
            return
        }
        test = .running
        let start = ContinuousClock.now
        Task {
            do {
                var answer = ""
                var model = client.modelLabel
                let turns = [ChatMessage(role: .user, text: "Reply with the single word: ready")]
                for try await event in client.reply(
                    context: "<nab_context sources=\"0\"></nab_context>", turns: turns)
                {
                    switch event {
                    case .text(let chunk): answer += chunk
                    case .model(let id): model = id
                    }
                }
                let elapsed = ContinuousClock.now - start
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                test =
                    answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? .failed("Connected, but the model sent an empty answer.")
                    : .passed(
                        "\(ModelNames.display(model)) answered in \(seconds.formatted(.number.precision(.fractionLength(1)))) s"
                    )
            } catch {
                test = .failed(error.localizedDescription)
            }
        }
    }
}
