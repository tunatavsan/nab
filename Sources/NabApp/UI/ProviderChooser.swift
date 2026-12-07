import NabAI
import SwiftUI

/// Picks the AI that answers: what is ready on this Mac comes first, then a model, then setup help for the rest.
/// The choice is written to `ai.settings` here; `onChosen` runs after it is saved. Used by the floating window when
/// a summary is asked for and no provider is set up, and by the welcome flow.
struct ProviderChooser: View {
    var onChosen: () -> Void
    /// When set, a "Later" button appears and calls it without saving anything.
    var onLater: (() -> Void)?
    /// A single line saying why the current provider cannot answer.
    var problem: String?

    @State private var assistant = Assistant.main
    @State private var ready: Set<ProviderKind> = []
    /// Providers being looked at right now.
    @State private var checking: Set<ProviderKind> = []
    /// Why a provider that has a key or an address still is not ready (the provider's own words).
    @State private var notes: [ProviderKind: String] = [:]
    @State private var detected = false
    /// The cards' order, fixed once the first look is complete so the grid never moves under the pointer (S-12).
    @State private var order: [ProviderKind]?
    @State private var selected: ProviderKind?
    @State private var model = ""
    /// Bumped when a CLI card is tapped again, so its guide looks again.
    @State private var recheck = 0
    /// Whether the title block shows; the welcome flow has its own heading.
    var showsTitle = true

    init(
        showsTitle: Bool = true, onChosen: @escaping () -> Void, onLater: (() -> Void)? = nil, problem: String? = nil
    ) {
        self.showsTitle = showsTitle
        self.onChosen = onChosen
        self.onLater = onLater
        self.problem = problem
    }

    private static let offered: [ProviderKind] = ProviderPriority.order

    private var ordered: [ProviderKind] { order ?? Self.offered }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if showsTitle || problem != nil {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    if showsTitle {
                        Text("Choose an AI for summaries").font(Typeface.heading).foregroundStyle(Palette.ink)
                    }
                    Text(problem ?? "Nab sends the transcript to the one you pick. You can change it in Settings.")
                        .font(Typeface.meta).foregroundStyle(problem == nil ? Palette.inkTertiary : Palette.error)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), spacing: Space.s)], alignment: .leading, spacing: Space.s
            ) {
                ForEach(ordered) { chip($0) }
            }
            if let kind = selected {
                detail(kind)
            }
            HStack(spacing: Space.s) {
                NabButton("Use \(selected?.shortTitle ?? "this")", kind: .primary, action: choose)
                    .disabled(!canChoose)
                if let onLater { NabButton("Later", kind: .ghost, action: onLater) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await detect() }
        .task { await driveTaps() }
        .task(id: selected) { startModel() }
    }

    private func chip(_ kind: ProviderKind) -> some View {
        let on = kind == selected
        let isReady = ready.contains(kind)
        return Button {
            tap(kind)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(isReady ? Palette.ok : Palette.lineStrong).frame(width: 7, height: 7)
                Text(kind.shortTitle).font(Typeface.meta).foregroundStyle(Palette.ink).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 30)
            .background(on ? Palette.selected : Palette.control, in: .capsule)
            .overlay(Capsule().strokeBorder(on ? Palette.accentInk : Palette.controlBorder))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.shortTitle), \(detected ? (isReady ? "ready" : "not set up") : "checking")")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    @ViewBuilder private func detail(_ kind: ProviderKind) -> some View {
        if kind.isCLI {
            CLIGuide(kind: kind, command: assistant?.settings.commands[kind], token: recheck) { state in
                if case .ready = state { ready.insert(kind) } else { ready.remove(kind) }
                UIProbe.log("chooser probe kind=\(kind.rawValue) ready=\(ready.contains(kind))")
            }
        } else if checking.contains(kind) {
            HStack(spacing: Space.s) {
                LimeSpinner()
                Text("Checking \(kind.shortTitle)…").font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
            }
        } else if !ready.contains(kind) {
            HStack(spacing: Space.s) {
                Text(missing(kind)).font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if !kind.isLocalServer {
                    NabButton("Open AI Settings", kind: .ghost) { assistant?.openSettings() }
                }
            }
        }
        if ready.contains(kind), let assistant {
            HStack(spacing: Space.s) {
                Text("Model").font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                ModelPicker(assistant: assistant, kind: kind, model: $model, surface: .chooser, style: .menu)
            }
        }
    }

    /// What is missing, in the provider's words when it answered.
    private func missing(_ kind: ProviderKind) -> String {
        if let note = notes[kind] { return note }
        if kind.isLocalServer { return "\(kind.shortTitle) is not running. Start its local server, then tap it again." }
        return kind == .custom
            ? "Add the server address in AI Settings." : "Add your \(kind.shortTitle) key in AI Settings."
    }

    private var canChoose: Bool {
        guard let kind = selected, ready.contains(kind) else { return false }
        return kind.isCLI || !model.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: Behavior

    private func choose() {
        guard let assistant, let kind = selected, canChoose else { return }
        var settings = assistant.settings
        settings.kind = kind
        settings.model = model.trimmingCharacters(in: .whitespaces)
        assistant.settings = settings
        // An unchanged value is not saved by the setter; the choice itself is what counts as "saved".
        settings.save()
        onChosen()
    }

    /// A card was tapped: it is selected, and looked at again, also when it already was selected (S-12).
    private func tap(_ kind: ProviderKind) {
        selected = kind
        UIProbe.log("chooser tap kind=\(kind.rawValue)")
        if kind.isCLI {
            recheck += 1
        } else {
            Task { await probe(kind) }
        }
    }

    /// Debug builds only: `NAB_CHOOSER_TAPS=<kind>@<seconds>,…` taps those cards as the chooser opens, through the
    /// same handler a click uses, for runs that have no way to click.
    private func driveTaps() async {
        #if DEBUG
            guard let raw = ProcessInfo.processInfo.environment["NAB_CHOOSER_TAPS"] else { return }
            var elapsed = 0.0
            for item in raw.split(separator: ",") {
                let parts = item.split(separator: "@")
                guard parts.count == 2, let kind = ProviderKind(rawValue: String(parts[0])),
                    let at = Double(parts[1])
                else { continue }
                try? await Task.sleep(for: .seconds(max(0, at - elapsed)))
                elapsed = max(elapsed, at)
                guard !Task.isCancelled else { return }
                tap(kind)
            }
        #endif
    }

    /// Looks at one provider that is not a CLI: a local server answers, a keyed or custom one must list its models.
    private func probe(_ kind: ProviderKind) async {
        guard let assistant, !kind.isCLI else { return }
        checking.insert(kind)
        defer { checking.remove(kind) }
        notes[kind] = nil
        let settings = assistant.settings
        var isReady = false
        if kind.isLocalServer {
            isReady = await ProviderProbe.serverRunning(baseURL: settings.baseURLs[kind] ?? kind.defaultBaseURL)
        } else {
            let key = kind.usesKey ? assistant.key(for: kind) : ""
            if ModelCatalog.isSetUp(kind, settings: settings, hasKey: !key.isEmpty) {
                // Looking at a provider never goes through the assistant, whose fetch also writes into the settings.
                var asked = settings
                asked.kind = kind
                await assistant.modelStore.refresh(asked, apiKey: key.isEmpty ? nil : key)
                switch assistant.modelStore.state(kind) {
                case .failed(let error):
                    notes[kind] =
                        error.keyRejected
                        ? "\(kind.shortTitle) rejected the key: \(error.message)"
                        : "Couldn't load \(kind.shortTitle)'s models: \(error.message)"
                case .idle, .loading: break
                case .loaded: isReady = true
                }
            }
        }
        guard !Task.isCancelled else { return }
        if isReady { ready.insert(kind) } else { ready.remove(kind) }
        UIProbe.log("chooser probe kind=\(kind.rawValue) ready=\(isReady)")
    }

    private func detect() async {
        guard let assistant else { return }
        let settings = assistant.settings
        // The servers and the keyed providers are looked at beside the CLIs, each by its own task.
        let others = Self.offered.filter { !$0.isCLI }.map { kind in Task { await probe(kind) } }
        await withTaskGroup(of: (ProviderKind, Bool).self) { group in
            for kind in [ProviderKind.claudeCLI, .codexCLI] {
                let command = settings.commands[kind]
                group.addTask {
                    if case .ready = await CLIStatus.check(kind, command: command) { return (kind, true) }
                    return (kind, false)
                }
            }
            for await (kind, isReady) in group {
                if isReady { ready.insert(kind) }
                UIProbe.log("chooser probe kind=\(kind.rawValue) ready=\(isReady)")
            }
        }
        for task in others { await task.value }
        detected = true
        // Decided once every check is in, by priority, not by whichever answered first.
        order = Self.offered.filter { ready.contains($0) } + Self.offered.filter { !ready.contains($0) }
        if selected == nil { selected = ProviderPriority.preselected(ready: ready, current: settings.kind) }
        if selected == nil { selected = settings.kind }
    }

    /// Looking at a provider starts from the model saved for it, and writes nothing.
    private func startModel() {
        guard let assistant, let kind = selected else {
            model = ""
            return
        }
        model = assistant.settings.models[kind] ?? kind.defaultModel
    }
}
