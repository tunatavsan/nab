import AppKit
import NabAI
import NabCore
import SwiftUI

/// The conversation of a session page: a centred thread, the empty and problem states, and the composer that
/// floats over the bottom. Answers stream in and cite timecodes; a click on a citation opens the transcript
/// drawer at that moment (⌘-click opens the video instead).
struct ChatView: View {
    let entryIDs: [String]
    let model: LibraryModel
    /// The passage open in the transcript drawer, so its chip in the answer is filled.
    var activeCitation: Citation?
    @State private var draft = ""
    @State private var choosing = false
    @State private var selection: TextSelection?
    @FocusState private var composing: Bool

    private var assistant: Assistant { model.assistant }

    var body: some View {
        let messages = assistant.conversation(entryIDs)?.messages ?? []
        let busy = assistant.isStreaming(entryIDs)
        ZStack(alignment: .bottom) {
            ZStack {
                if messages.isEmpty {
                    intro.transition(.page)
                } else {
                    thread(messages, busy: busy).transition(.page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            composer(busy: busy)
        }
        .environment(\.openURL, OpenURLAction(handler: cite))
        .task(id: entryIDs) { await assistant.load(entryIDs) }
        .onAppear { composing = model.composerOnOpen }
        .onChange(of: model.composerToken) { composing = true }
    }

    /// Videos in the order the model numbers them.
    private var ordered: [Entry] {
        let ids = assistant.conversation(entryIDs)?.entryIDs ?? entryIDs
        return ids.compactMap { model.center.entry($0) }.filter { $0.capture != nil }
    }

    // MARK: Thread

    private func thread(_ messages: [ChatMessage], busy: Bool) -> some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    threadHeader(messages, busy: busy)
                    ForEach(messages) { message in
                        MessageView(
                            message: message, isLast: message.id == messages.last?.id,
                            streaming: busy && message.id == messages.last?.id,
                            assistant: assistant, entryIDs: entryIDs, activeCitation: activeCitation,
                            askInWindow: model.askInWindow.map { open in { open(entryIDs) } }
                        )
                        .transition(.rise)
                    }
                }
                .frame(maxWidth: Space.chatWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.xl)
                .padding(.top, Space.xl)
                .padding(.bottom, 120)
                .frame(minHeight: proxy.size.height, alignment: .top)
                .animation(Motion.settle, value: messages.count)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollIndicators(.automatic)
        }
    }

    private func threadHeader(_ messages: [ChatMessage], busy: Bool) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title(messages))
                    .font(Typeface.display)
                    .tracking(-0.4)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(meta(messages)).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: Space.s)
            HStack(spacing: Space.xs) {
                NabButton("Copy chat", kind: .ghost, action: model.copyChat)
                    .help("Copy this conversation as text")
                NabButton("Clear chat", kind: .ghost) { assistant.clear(entryIDs) }
                    .disabled(busy)
                    .help("Clear this chat; Undo is offered for a few seconds")
            }
        }
    }

    private func title(_ messages: [ChatMessage]) -> String {
        if entryIDs.count == 1, let video = ordered.first { return video.title }
        guard let first = messages.first(where: { $0.role == .user }) else { return counted }
        guard first.isSummaryRequest else { return first.text }
        return ChatPreview.summaryTitle(firstName: ordered.first?.title, count: entryIDs.count, counted: counted)
    }

    /// What the chat is about, by kind: "2 videos and 3 photos".
    private var counted: String {
        RackText.count(Tally(entryIDs.compactMap { model.center.entry($0) }))
    }

    private func meta(_ messages: [ChatMessage]) -> String {
        let model = messages.last { $0.role == .assistant && !$0.failed }?.model ?? assistant.client.modelLabel
        let when = messages.first.map { ChatStamp.string(for: $0.date) }
        return [when, ModelNames.display(model)].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Empty

    private var intro: some View {
        let ready = !ordered.isEmpty
        let problem = assistant.client.problem
        return VStack(spacing: Space.l) {
            Image(systemName: "sparkles")
                .font(Typeface.iconHero)
                .foregroundStyle(Palette.accentInk)
                .frame(width: 48, height: 48)
                .background(Palette.accentWash, in: .circle)
            VStack(spacing: Space.xs) {
                Text(entryIDs.count == 1 ? "Ask about this" : "Ask across \(counted)")
                    .font(Typeface.title)
                    .foregroundStyle(Palette.ink)
                Text(
                    ready
                        ? (ordered.contains { $0.capture?.transcript != nil }
                            ? "Answers come from the transcript and cite the moment they rest on."
                            : "Answers come from the title and the description.")
                        : AskScope.waitingLabel
                )
                .font(Typeface.meta)
                .foregroundStyle(Palette.inkTertiary)
                .multilineTextAlignment(.center)
            }
            if problem != nil || choosing {
                ProviderChooser(
                    onChosen: {
                        choosing = false
                        Task { await assistant.summarizeIfNew(entryIDs) }
                    }, problem: problem
                )
                .padding(.top, Space.s)
            } else {
                NabButton("Summarize", kind: .primary, size: .large) {
                    // A first summary asks which AI to use; `summarizeIfNew` loads the saved chat first.
                    if AISettings.isSaved { Task { await assistant.summarizeIfNew(entryIDs) } } else { choosing = true }
                }
                .disabled(!ready)
                .padding(.top, Space.xs)
                VStack(spacing: Space.xxs) {
                    ForEach(suggestions, id: \.self) { question in
                        SuggestionRow(text: question, enabled: ready) { assistant.ask(question, about: entryIDs) }
                    }
                }
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.bottom, 80)
        .frame(maxWidth: 460)
    }

    private var suggestions: [String] {
        AskScope.presets(single: entryIDs.count == 1, hasTranscript: ordered.contains { $0.capture?.transcript != nil })
    }

    // MARK: Composer

    private func composer(busy: Bool) -> some View {
        let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ordered.isEmpty
        return HStack(alignment: .bottom, spacing: 6) {
            TextField(
                entryIDs.count == 1 ? "Ask about this" : "Ask about these", text: $draft,
                selection: $selection, axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(Typeface.body)
            .foregroundStyle(Palette.ink)
            .lineLimit(1...8)
            .focused($composing)
            .onSubmit(send)
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers.contains(.option) || press.modifiers.contains(.shift) else { return .ignored }
                insertNewline()
                return .handled
            }
            .padding(.vertical, 9)
            .accessibilityLabel("Ask a question")
            ScopeMenu(ids: entryIDs, model: model)
                .padding(.bottom, 4)
            ModelMenu(assistant: assistant)
                .padding(.bottom, 4)
            EffortMenu(assistant: assistant)
                .padding(.bottom, 4)
            SendButton(stop: busy, enabled: busy || canSend) {
                if busy { assistant.stop(entryIDs) } else { send() }
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.composer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.composer, style: .continuous)
                .strokeBorder(composing ? Palette.lineStrong : Palette.line)
        )
        .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
        .animation(Motion.snap, value: composing)
        .frame(maxWidth: Space.chatWidth)
        .padding(.horizontal, Space.xl)
        .padding(.bottom, 18)
    }

    private func send() {
        guard !assistant.isStreaming(entryIDs), !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        if assistant.ask(draft, about: entryIDs) { draft = "" }
    }

    /// ⌥Return: a line break at the cursor.
    private func insertNewline() {
        insertLineBreak(into: &draft, selection: &selection)
    }

    /// Links in an answer arrive here, written or selectable: timecodes stay in the app, other links go through
    /// `AnswerLinks`.
    private func cite(_ url: URL) -> OpenURLAction.Result {
        guard let citation = Citation(url: url) else { return AnswerLinks.handle(url) }
        model.open(citation)
        return .handled
    }
}

/// ⌥Return in a field: a line break at the cursor, or at the end when nothing is selected.
func insertLineBreak(into text: inout String, selection: inout TextSelection?) {
    if let current = selection, case .selection(let range) = current.indices {
        let offset = text.distance(from: text.startIndex, to: range.lowerBound)
        text.replaceSubrange(range, with: "\n")
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: offset + 1))
    } else {
        text += "\n"
    }
}

/// A question as a quiet bubble on the right; a summary request is a label, not the long instruction.
struct QuestionBubble: View {
    let text: String
    var isSummary = false

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Group {
                if isSummary {
                    Label {
                        Text("Summarize")
                    } icon: {
                        Image(systemName: "sparkles").foregroundStyle(Palette.accentInk)
                    }
                    .font(Typeface.rowTitle)
                } else {
                    Text(text).font(Typeface.body).textSelection(.enabled)
                }
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Palette.selected,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: Radius.bubble, bottomLeadingRadius: Radius.bubble, bottomTrailingRadius: 4,
                    topTrailingRadius: Radius.bubble, style: .continuous)
            )
            .frame(maxWidth: 440, alignment: .trailing)
        }
    }
}

/// One turn. Questions sit on the right in a quiet bubble; answers run full width as Markdown.
struct MessageView: View {
    let message: ChatMessage
    let isLast: Bool
    let streaming: Bool
    let assistant: Assistant
    let entryIDs: [String]
    var activeCitation: Citation?
    /// The model name, Copy and Answer again under a finished answer; the floating window leaves them out.
    var showsActions = true
    /// Adds "Ask in floating window" to the last answer's actions.
    var askInWindow: (() -> Void)?
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The clock of an answer still writing itself in; nil once it is fully drawn, or for saved answers.
    private var clock: RevealClock? {
        guard message.role == .assistant, !message.failed,
            let clock = RevealClock.clock(for: message.id, streaming: streaming), !clock.finished
        else { return nil }
        return clock
    }

    var body: some View {
        switch message.role {
        case .user: question
        case .assistant: answer
        }
    }

    private var question: some View {
        QuestionBubble(text: message.text, isSummary: message.isSummaryRequest)
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if message.failed {
                failure
            } else if message.text.isEmpty {
                ThinkingDots(
                    label: AskScope.readingLabel(
                        transcripts: assistant.transcriptCount(entryIDs), total: entryIDs.count))
            } else {
                MarkdownText(source: message.text, clock: reduceMotion ? nil : clock, active: activeCitation)
                if message.stopped == true {
                    Text("Stopped").font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                }
            }
            if showsActions, !streaming, !message.failed {
                HStack(spacing: Space.m) {
                    if let name = message.model {
                        Text(ModelNames.display(name)).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                    }
                    CopyAction(text: message.text)
                    if isLast {
                        MessageAction(title: "Answer again", help: "Ask the last question again") {
                            assistant.regenerate(entryIDs)
                        }
                        if let askInWindow {
                            MessageAction(title: "Ask in floating window", help: "Continue in the floating AI window") {
                                askInWindow()
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .opacity(hovering || isLast ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
    }

    private var failure: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Label {
                Text(message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(Typeface.body)
            .foregroundStyle(Palette.error)
            if isLast {
                HStack(spacing: Space.s) {
                    NabButton("Try Again") { assistant.regenerate(entryIDs) }
                    NabButton("AI Settings", kind: .ghost, action: assistant.openSettings)
                }
            }
        }
    }
}

/// The model chip: the shared model picker, the provider, and a way into Settings.
/// Also meant for the floating AI window.
struct ModelMenu: View {
    @Bindable var assistant: Assistant

    var body: some View {
        ModelPicker(
            assistant: assistant, kind: assistant.settings.kind, model: $assistant.settings.model, surface: .chip,
            style: .menu
        ) {
            Menu("Provider") {
                ForEach(ProviderKind.allCases) { provider in providerItem(provider) }
            }
            Button("AI Settings…", action: assistant.openSettings)
        }
        .help("Applies to every new answer")
    }

    /// A provider that is not set up says so and opens Settings; the active provider stays as it is.
    private func providerItem(_ provider: ProviderKind) -> some View {
        let ready = ModelCatalog.isSetUp(
            provider, settings: assistant.settings,
            hasKey: provider.usesKey && !assistant.key(for: provider).isEmpty)
        return Button {
            if ready { assistant.settings.kind = provider } else { assistant.openSettings() }
        } label: {
            let text = ready ? provider.shortTitle : "\(provider.shortTitle) · set up"
            if provider == assistant.settings.kind {
                Label(text, systemImage: "checkmark")
            } else {
                Text(text)
            }
        }
    }
}

/// Which items a question is about: all of the session, or one of them.
private struct ScopeMenu: View {
    let ids: [String]
    let model: LibraryModel

    /// The items to choose from: this page's, or the open session's when the page shows one of them.
    private var pool: [String] {
        if ids.count > 1 { return ids }
        let session = model.currentSessionIDs()
        return session.count > 1 && session.contains(ids.first ?? "") ? session : ids
    }

    var body: some View {
        let pool = pool
        if pool.count > 1 {
            MenuChip(title: ids.count > 1 ? "All \(ids.count)" : "This one") {
                Button {
                    model.go(.session(pool))
                } label: {
                    row("All \(pool.count)", on: ids.count > 1)
                }
                Divider()
                ForEach(Array(pool.enumerated()), id: \.element) { index, id in
                    Button {
                        model.go(.session([id]))
                    } label: {
                        row("\(index + 1) · \(model.center.entry(id)?.title ?? id)", on: ids == [id])
                    }
                }
            }
            .help("Which to ask about")
        }
    }

    @ViewBuilder private func row(_ title: String, on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

private struct SuggestionRow: View {
    let text: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                Text(text).font(Typeface.body).multilineTextAlignment(.leading)
                Spacer(minLength: Space.s)
                Image(systemName: "arrow.up.right").font(Typeface.iconSmall)
                    .opacity(hovering ? 1 : 0)
                    .offset(x: hovering ? 0 : -3)
            }
            .foregroundStyle(hovering ? Palette.ink : Palette.inkSecondary)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .background(hovering ? Palette.hover : .clear, in: .rect(cornerRadius: Radius.row, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .disabled(!enabled)
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
    }
}

struct SendButton: View {
    let stop: Bool
    let enabled: Bool
    var size: CGFloat = 36
    /// A plain control circle instead of dimmed lime when nothing can be sent.
    var neutralWhenIdle = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: stop ? "stop.fill" : "arrow.up")
                .font(stop ? Typeface.iconAction : Typeface.iconButton)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(enabled ? Palette.onAccent : Palette.inkTertiary)
                .frame(width: size, height: size)
                .background(
                    enabled ? Palette.accent : (neutralWhenIdle ? Palette.control : Palette.accentSoft), in: .circle
                )
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .animation(Motion.snap, value: stop)
        .animation(Motion.snap, value: enabled)
        .accessibilityLabel(stop ? "Stop" : "Send")
        .help(stop ? "Stop" : "Send (Return) · new line: ⌥Return")
    }
}

/// A quiet text action under an answer.
private struct MessageAction: View {
    let title: String
    var symbol: String?
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(Typeface.iconSmall) }
                Text(title).font(Typeface.meta)
            }
            .foregroundStyle(hovering ? Palette.accentInk : Palette.inkTertiary)
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(scale: 0.96))
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help(help)
        .accessibilityLabel(title)
    }
}

private struct CopyAction: View {
    let text: String
    @State private var copied = false

    var body: some View {
        MessageAction(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : nil, help: "Copy answer") {
            Pasteboard.copy(text)
            withAnimation(Motion.snap) { copied = true }
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                withAnimation(Motion.settle) { copied = false }
            }
        }
    }
}

struct ThinkingDots: View {
    let label: String

    var body: some View {
        HStack(spacing: Space.s) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Palette.accent)
                        .frame(width: 5, height: 5)
                        .pulsing(low: 0.25, duration: 0.55, delay: Double(index) * 0.18)
                }
            }
            Text(label + "…").font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
        }
        .frame(height: 22)
    }
}
