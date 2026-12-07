import AppKit
import Carbon.HIToolbox
import NabAI
import NabCore
import SwiftUI

/// What the floating window is asking about, what the user typed, and the hooks its controller fills in.
@MainActor @Observable
final class AskModel {
    var scope = AskScope.session {
        didSet { lockState.reset() }
    }
    /// The open session's records, read live: still-fetching ones and the front tab's record are in it, and it
    /// follows the session as captures land. Reading it in a view body tracks the session.
    @ObservationIgnored var session: () -> [String] = { [] }
    var sessionIDs: [String] { session() }
    var latestID: String?
    /// The record the shortcut just nabbed from the front tab; it stands in for "latest" even while it is still being read.
    var focusID: String?
    /// Records handed in by a caller that are neither the session nor the latest one.
    var pinned: [String]?
    /// The records of the chat a question was sent or held in; the window stays on it until the picker or a reopen.
    var lockState = AskLockState()
    var locked: [String]? { lockState.ids }
    /// A question went in: stay on its chat.
    func didAsk(_ ids: [String]) { lockState.lock(ids) }
    /// Unsent text per chat (A-2): closing, a trip to Settings or a refused send keep it; sending clears it.
    var drafts: [String: String] = [:]
    /// The text in the field: the draft of the chat the window is on.
    var draft: String {
        get { drafts[Conversation.id(for: ids)] ?? "" }
        set { drafts[Conversation.id(for: ids)] = newValue }
    }
    /// Set when the window came from a link or with a draft: no summary goes out until the user asks for one.
    var holdsSummary = false
    /// Bumped to move the cursor into the field.
    var focusRequest = 0
    /// Shows the provider chooser: a summary was asked for and the user never chose an AI.
    var choosing = false

    @ObservationIgnored var cite: (Citation) -> Void = { _ in }
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var ensureSummary: () -> Void = {}
    @ObservationIgnored var later: () -> Void = {}
    @ObservationIgnored var summarize: () -> Void = {}
    @ObservationIgnored var sent: (AskScope, Bool, Int) -> Void = { _, _, _ in }
    @ObservationIgnored var setHeight: (CGFloat) -> Void = { _ in }

    var latest: String? { focusID ?? latestID }
    var ids: [String] {
        AskScope.windowIDs(locked: locked, pinned: pinned, scope: scope, session: sessionIDs, latest: latest)
    }
    var showsPicker: Bool { pinned == nil && AskScope.offersChoice(session: sessionIDs, latest: latest) }
}

enum AskMetrics {
    static let width: CGFloat = 700
    static let topOffset: CGFloat = 80
    static let answerMaxHeight: CGFloat = 360
}

/// A glass panel near the top centre of the screen to ask about the open session or the latest video without
/// opening the library. Streaming and saving stay in `Assistant`, so closing the window never stops an answer.
@MainActor
final class AskWindowController {
    private let panel: FloatingPanel
    private let model = AskModel()
    /// Where the window is: open, gone, or stepped aside to the pill. Every move goes through `AskPresence.next`.
    private(set) var presence = AskPresence.hidden
    private let pill: FloatingPanel
    private let pillModel = PillModel()
    private let center: CaptureCenter
    private let assistant: Assistant
    private let openLibrary: ([String]) -> Void
    private let openVideo: (String, TimeInterval) -> Void
    private var monitors: [Any] = []
    /// When a timecode was last followed; the clicks that its consequences cause elsewhere do not close the window.
    private var lastCitation: Date?

    /// A window on its way out counts as closed, so a click or shortcut during the animation opens it again.
    var isVisible: Bool { panel.isVisible && !panel.isClosing }

    init(
        center: CaptureCenter, assistant: Assistant, openLibrary: @escaping ([String]) -> Void,
        openVideo: @escaping (String, TimeInterval) -> Void
    ) {
        self.center = center
        self.assistant = assistant
        self.openLibrary = openLibrary
        self.openVideo = openVideo
        let model = model
        panel = FloatingPanel(size: NSSize(width: AskMetrics.width, height: 360), cornerRadius: Radius.ring) {
            AskView(model: model, assistant: assistant, center: center)
        }
        let pillModel = pillModel
        pill = FloatingPanel(
            size: NSSize(width: PillMetrics.height, height: PillMetrics.height), cornerRadius: Radius.ring
        ) {
            AskPill(model: pillModel, assistant: assistant, center: center)
        }
        pillModel.open = { [weak self] in self?.handle(.pillClick) }
        pillModel.dismiss = { [weak self] in self?.handle(.pillDismiss) }
        model.cite = { [weak self] in self?.open($0) }
        model.openSettings = { [weak self] in
            self?.close()
            assistant.openSettings()
        }
        model.ensureSummary = { [weak self] in self?.ensureSummary() }
        model.later = { [weak self] in self?.close() }
        model.summarize = { [weak self] in _ = self?.summarizeNow() }
        model.sent = { [weak self] scope, pinned, count in self?.markUsed(scope: scope, pinned: pinned, count: count) }
        model.session = {
            AskScope.sessionMembers(
                center.session.map { (id: $0.id, hasCapture: $0.capture != nil, reading: $0.phase == .fetching) })
        }
        model.setHeight = { [weak self] in self?.panel.setHeight($0) }
    }

    /// Opens the window. `ids` come from a caller that already knows what to ask about; without them it opens on
    /// the session, or on the latest video when the session is empty. A link can come from any web page, so with
    /// `holdsSummary` (and with a `draft`, which only fills the field) nothing is sent until the user asks. A `focus`
    /// is the record the shortcut nabbed from the front tab: the scope starts on it whatever the session holds.
    func show(ids: [String]? = nil, focus: String? = nil, draft: String? = nil, holdsSummary: Bool = false) {
        // A new opening turns the pill back into the window; the pill's answer keeps coming (T2.4).
        if case .pill = presence { hidePill() }
        model.choosing = false
        refresh()
        model.lockState.reset()
        model.focusID = focus
        if focus != nil {
            model.scope = AskScope.initial(sessionIDs: model.sessionIDs, focus: focus)
            model.pinned = nil
        } else if let ids {
            let ready = model.sessionIDs.filter { center.entry($0)?.capture != nil }
            switch AskScope.placement(handed: ids, session: model.sessionIDs, readySession: ready, latest: model.latest)
            {
            case .session:
                model.scope = .session
                model.pinned = nil
            case .latest:
                model.scope = .latest
                model.pinned = nil
            case .pinned:
                model.pinned = ids
            }
        } else {
            model.pinned = nil
            model.scope = AskScope.initial(sessionIDs: model.sessionIDs)
        }
        if let draft { model.draft = draft }
        model.holdsSummary = holdsSummary || draft != nil
        ensureSummary()
        guard !isVisible else {
            model.focusRequest += 1
            panel.makeKey()
            become(.window, chat: model.ids)
            return
        }
        // Reopened while closing: `present` cancels the close animation, and the panel stays where it is.
        if !panel.isVisible { panel.placeTopCenter(offset: AskMetrics.topOffset) }
        presentWindow()
    }

    /// The close command (⌘W, the close button, "Later", a trip to Settings or the library): the window goes and no
    /// pill comes, whatever is being written. A pill on screen stays.
    func close() {
        if presence == .window { handle(.closeCommand) }
    }

    /// Every way the window or its pill moves: the event and what the window knows go through the table.
    func handle(_ event: AskEvent) {
        let ids = presence == .window ? model.ids : pillModel.ids
        let context = AskContext(
            busy: assistant.isStreaming(ids) || assistant.isWaiting(ids), pinned: false,
            sinceCitation: lastCitation.map { Date.now.timeIntervalSince($0) })
        let next = AskPresence.next(presence, event, context)
        guard next != presence else { return }
        switch (presence, next) {
        case (.window, .pill(let phase)): stepAside(phase)
        case (.window, .hidden): hideWindow()
        case (.pill, .window):
            hidePill()
            // The same chat, where the window was: `show()` is not called, so nothing about the scope changes.
            presentWindow()
        case (.pill, .hidden):
            if event == .pillDismiss { assistant.markSeen(Conversation.id(for: pillModel.ids)) }
            hidePill()
            become(.hidden, chat: pillModel.ids)
        case (.pill, .pill(let phase)):
            pillModel.phase = phase
            become(next, chat: pillModel.ids)
            if phase == .ready, pill.pulse() { UIProbe.log("pill pulse") }
        default: break
        }
    }

    /// An answer ended; the pill on its chat turns ready or failed.
    func answerEnded(chat: String, failed: Bool) {
        guard case .pill = presence, Conversation.id(for: pillModel.ids) == chat else { return }
        handle(.answerFinished(failed: failed))
    }

    /// The window is on screen on this chat.
    func shows(chat: String) -> Bool { presence == .window && Conversation.id(for: model.ids) == chat }

    private func presentWindow() {
        panel.present(probe: "ask.open")
        panel.makeKey()
        model.focusRequest += 1
        install()
        become(.window, chat: model.ids)
        assistant.markSeen(Conversation.id(for: model.ids))
    }

    private func hideWindow() {
        removeMonitors()
        model.choosing = false
        panel.dismiss(probe: "ask.close")
        become(.hidden, chat: model.ids)
    }

    /// Busy and sent away: the window goes and the pill comes, on the screen the window was on.
    private func stepAside(_ phase: PillPhase) {
        let screen = panel.screen
        removeMonitors()
        model.choosing = false
        pillModel.ids = model.ids
        pillModel.phase = phase
        panel.dismiss(probe: "ask.close")
        placePill(on: screen)
        pill.present(probe: "pill.open")
        become(.pill(phase), chat: pillModel.ids)
        // The pill's text is laid out on the next pass; size it again then.
        DispatchQueue.main.async { [weak self] in self?.placePill(on: screen) }
    }

    private func placePill(on screen: NSScreen?) {
        pill.fitContent()
        pill.placeTopCenter(offset: PillMetrics.topOffset, on: screen)
    }

    private func hidePill() {
        pill.dismiss(probe: "pill.close")
    }

    private func become(_ next: AskPresence, chat ids: [String]) {
        let changed = next != presence
        presence = next
        guard changed else { return }
        let name =
            switch next {
            case .hidden: "hidden"
            case .window: "window"
            case .pill(let phase): "pill(\(phase))"
            }
        UIProbe.log("ask presence=\(name) chat=\(Conversation.id(for: ids)) draft=\(model.draft.count)")
        if case .pill(let phase) = next { UIProbe.log("pill phase=\(phase)") }
    }

    #if DEBUG
        /// `NAB_OPEN`'s `ask:<name>` steps: the window's own events, driven without real keys or clicks.
        func simulate(_ name: String) {
            let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
            let text = parts.count == 2 ? parts[1].removingPercentEncoding ?? parts[1] : ""
            switch parts.first ?? "" {
            case "escape": handle(.escape)
            case "close": handle(.closeCommand)
            case "outside": handle(.outsideClick)
            case "pill": handle(.pillClick)
            case "dismiss": handle(.pillDismiss)
            case "summarize": summarizeNow()
            case "draft": model.draft = text
            case "send":
                model.draft = text
                send()
            default: UIProbe.log("hook unknown=ask:\(name)")
            }
        }
    #endif

    /// A click outside: a busy window steps aside to the pill, an idle one closes, unless the click is what following
    /// a timecode just caused (the browser coming forward, the Automation prompt it can raise, the player or the
    /// library opening).
    private func closeForOutsideClick() {
        handle(.outsideClick)
    }

    /// Sends the field's text about the window's records, as the send button does; a refused send keeps the draft.
    private func send() {
        let ids = model.ids
        guard !assistant.isStreaming(ids), !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let (scope, pinned) = (model.scope, model.pinned != nil)
        if assistant.ask(model.draft, about: ids) {
            model.draft = ""
            model.didAsk(ids)
            markUsed(scope: scope, pinned: pinned, count: ids.count)
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    /// Follows a timecode from an answer: it plays through the router and the window stays, or with ⌘ held opens the
    /// transcript in the library and the window closes (A-13).
    func open(_ citation: Citation) {
        lastCitation = .now
        let ids = model.ids
        // Resolved in the chat's own order, the order the pack was numbered in (A-11).
        let order = assistant.conversation(ids)?.entryIDs ?? ids
        guard
            let id = PackNumbering.entryID(
                forVideo: citation.video, in: order, readable: { [center] in center.entry($0)?.capture != nil })
        else { return }
        if NSEvent.modifierFlags.contains(.command) {
            openVideo(id, citation.seconds)
            close()
        } else {
            PlaybackRouter.shared.play(entryID: id, at: citation.seconds)
        }
    }

    private func refresh() {
        // Opening the window uses nothing up: the session counts as used when something is sent about it.
        model.latestID = AskScope.latestID(
            in: center.entries.map { AskScope.Candidate(id: $0.id, addedAt: $0.addedAt, hasCapture: $0.capture != nil) }
        )
    }

    /// Summarizes unless the chat exists. When the user never chose an AI, or the chosen one cannot answer, the
    /// window shows the provider chooser instead; choosing starts the summary.
    private func ensureSummary() {
        let ids = model.ids
        guard !ids.isEmpty, !model.holdsSummary else { return }
        // What the summary is about is fixed now; the chat may load for a while.
        let scope = model.scope
        let pinned = model.pinned != nil
        let generation = model.lockState.generation
        Task {
            await assistant.load(ids)
            guard assistant.conversation(ids)?.messages.isEmpty ?? true else { return }
            if assistant.needsProviderChoice {
                model.choosing = true
            } else {
                if assistant.summarize(ids) {
                    // Only if the scope and the window are still where the summary was asked.
                    model.lockState.lock(ids, ifGeneration: generation)
                    markUsed(scope: scope, pinned: pinned, count: ids.count)
                } else {
                    // Nothing went out: the Summarize view comes back instead of a wait that never ends.
                    model.holdsSummary = true
                }
            }
        }
    }

    /// Something went out: in the session scope that uses the open session up, so the next nab starts a new one.
    private func markUsed(scope: AskScope, pinned: Bool, count: Int) {
        if AskScope.sendUsesSession(scope: scope, pinned: pinned, count: count) {
            center.consumeSession()
        }
    }

    /// ⌘↩ and the Summarize button: the one way a summary starts, and only on a chat with nothing in it.
    @discardableResult
    private func summarizeNow() -> Bool {
        let ids = model.ids
        guard !ids.isEmpty,
            AskScope.canSummarize(
                chatIsEmpty: assistant.conversation(ids)?.messages.isEmpty ?? true, busy: assistant.isStreaming(ids),
                waiting: assistant.isWaiting(ids))
        else { return true }
        model.holdsSummary = false
        ensureSummary()
        return true
    }

    private func toggleScope() {
        guard model.showsPicker else { return }
        model.scope = model.scope.toggled(offered: true)
    }

    private func copyAnswer() {
        guard
            let text = assistant.conversation(model.ids)?.messages.last(where: { $0.role == .assistant && !$0.failed }),
            !text.text.isEmpty
        else { return }
        Pasteboard.copy(text.text)
    }

    private func openInLibrary() {
        let ids = model.ids
        close()
        if !ids.isEmpty { openLibrary(ids) }
    }

    // MARK: Events

    private func install() {
        removeMonitors()
        if !UIProbe.ignoresOutsideClicks { installClickMonitors() }
        monitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.panel else { return event }
                return self.handle(event) ? nil : event
            } as Any)
    }

    private func installClickMonitors() {
        monitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeForOutsideClick() }
            } as Any)
        monitors.append(
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, event.window !== self.panel, !MiniPlayer.shared.owns(event.window) else { return event }
                self.closeForOutsideClick()
                return event
            } as Any)
    }

    /// The panel never activates Nab, so the main menu's Edit shortcuts do not reach the field; they are routed
    /// here, along with the window's own keys.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = Int(event.keyCode)
        if flags.isEmpty {
            switch key {
            case kVK_Escape:
                handle(.escape)
                return true
            case kVK_Tab:
                toggleScope()
                return true
            default: return false
            }
        }
        guard flags.contains(.command), !flags.contains(.option), !flags.contains(.control) else { return false }
        switch (key, flags.contains(.shift)) {
        case (kVK_ANSI_W, false):
            close()
            return true
        case (kVK_ANSI_O, false):
            openInLibrary()
            return true
        case (kVK_Return, false), (kVK_ANSI_KeypadEnter, false):
            return summarizeNow()
        case (kVK_ANSI_C, false):
            if let field = panel.firstResponder as? NSTextView, field.selectedRange().length > 0 {
                return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            }
            copyAnswer()
            return true
        case (kVK_ANSI_V, false): return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        case (kVK_ANSI_X, false): return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
        case (kVK_ANSI_A, false): return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        case (kVK_ANSI_Z, false): return NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        case (kVK_ANSI_Z, true): return NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        default: return false
        }
    }
}

// MARK: View

struct AskView: View {
    @Bindable var model: AskModel
    let assistant: Assistant
    let center: CaptureCenter
    @FocusState private var composing: Bool
    @State private var answerHeight: CGFloat = 120

    var body: some View {
        let ids = model.ids
        let messages = assistant.conversation(ids)?.messages ?? []
        let busy = assistant.isStreaming(ids)
        VStack(spacing: 8) {
            header(ids)
            hairline
            answerCell(ids, messages: messages, busy: busy)
            hairline
            composer(ids, busy: busy)
            hints(
                chatIsEmpty: messages.isEmpty, scopePickerVisible: model.showsPicker,
                busy: assistant.isStreaming(ids) || assistant.isWaiting(ids), hasRecords: !ids.isEmpty,
                hasAnswer: messages.contains { $0.role == .assistant && !$0.failed })
        }
        .padding(8)
        .frame(width: AskMetrics.width)
        .ring()
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            model.setHeight($0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.openURL, OpenURLAction(handler: cite))
        .task(id: ids) { await assistant.load(ids) }
        .onChange(of: model.focusRequest, initial: true) { composing = true }
    }

    private func cite(_ url: URL) -> OpenURLAction.Result {
        guard let citation = Citation(url: url) else { return AnswerLinks.handle(url) }
        model.cite(citation)
        return .handled
    }

    private var hairline: some View {
        Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 10)
    }

    // MARK: Header

    /// The other side of the picker names the record itself, so it reads right for a photo as for a video.
    private var latestTitle: String {
        model.latest.flatMap { center.entry($0)?.title }.map(AskScope.shortTitle) ?? "Latest"
    }

    private func header(_ ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if model.showsPicker {
                    SegmentedPicker(
                        [
                            (value: AskScope.session, title: "Session · \(model.sessionIDs.count)"),
                            (value: AskScope.latest, title: latestTitle),
                        ], selection: $model.scope)
                    Keycap("⇥")
                }
                Spacer(minLength: 0)
                ModelMenu(assistant: assistant)
                EffortMenu(assistant: assistant)
            }
            let videos = ids.compactMap { center.entry($0) }
            if !videos.isEmpty {
                ChipFlow(spacing: 6) { ForEach(videos) { VideoChip(entry: $0) } }
            }
        }
        .padding(.init(top: 10, leading: 10, bottom: 12, trailing: 10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Answer

    private func answerCell(_ ids: [String], messages: [ChatMessage], busy: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                answerContent(ids, messages: messages, busy: busy)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                answerHeight = $0
            }
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollIndicators(.automatic)
        .frame(height: min(answerHeight, AskMetrics.answerMaxHeight))
        .animation(Motion.settle, value: messages.count)
    }

    @ViewBuilder
    private func answerContent(_ ids: [String], messages: [ChatMessage], busy: Bool) -> some View {
        if ids.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Nothing to ask about yet").font(Typeface.heading).foregroundStyle(Palette.ink)
                Text("Nab a link, then ask about it here.")
                    .font(Typeface.body).foregroundStyle(Palette.inkTertiary)
            }
        } else if let answer = messages.last(where: { $0.role == .assistant }) {
            let question = messages.last { $0.role == .user }
            ForEach(AskScope.notes(in: messages), id: \.self) { note in
                Text(note).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
            }
            Text(
                AskScope.heading(
                    summary: question?.isSummaryRequest ?? false, question: question?.text,
                    tally: Tally(ids.compactMap { center.entry($0) }),
                    title: ids.count == 1 ? center.entry(ids[0])?.title : nil)
            )
            .font(Typeface.label)
            .tracking(0.3)
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            MessageView(
                message: answer, isLast: answer.id == messages.last?.id,
                streaming: busy && answer.id == messages.last?.id,
                assistant: assistant, entryIDs: ids, showsActions: false)
        } else {
            switch AskScope.emptyState(
                choosing: model.choosing, providerProblem: assistant.client.problem != nil,
                waiting: assistant.isWaiting(ids), busy: busy)
            {
            case .chooser:
                ProviderChooser(
                    onChosen: {
                        model.choosing = false
                        if !model.holdsSummary { model.ensureSummary() }
                    }, onLater: model.later, problem: assistant.client.problem)
            case .waiting:
                ThinkingDots(label: AskScope.waitingLabel)
            case .reading:
                ThinkingDots(
                    label: AskScope.readingLabel(
                        transcripts: ids.count { center.entry($0)?.capture?.transcript != nil }, total: ids.count))
            case .summarize:
                VStack(alignment: .leading, spacing: Space.m) {
                    Text("Ask a question below, or start with a summary.")
                        .font(Typeface.body).foregroundStyle(Palette.inkSecondary)
                    NabButton("Summarize", kind: .primary) { model.summarize() }
                }
            }
        }
    }

    // MARK: Composer

    private func composer(_ ids: [String], busy: Bool) -> some View {
        let placeholder = (assistant.conversation(ids)?.messages.isEmpty ?? true) ? "Ask a question" : "Ask a follow-up"
        let canSend = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ids.isEmpty
        return HStack(spacing: 8) {
            TextField(placeholder, text: $model.draft)
                .textFieldStyle(.plain)
                .font(Typeface.body)
                .foregroundStyle(Palette.ink)
                .focused($composing)
                .onSubmit { send(ids) }
                .accessibilityLabel(placeholder)
            SendButton(stop: busy, enabled: busy || canSend, size: 32, neutralWhenIdle: true) {
                busy ? assistant.stop(ids) : send(ids)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 48)
        .background(Palette.raised, in: .rect(cornerRadius: Radius.cell, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.cell, style: .continuous).strokeBorder(Palette.line))
    }

    private func send(_ ids: [String]) {
        guard !assistant.isStreaming(ids), !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let (scope, pinned) = (model.scope, model.pinned != nil)
        if assistant.ask(model.draft, about: ids) {
            model.draft = ""
            model.didAsk(ids)
            model.sent(scope, pinned, ids.count)
        }
    }

    // MARK: Hints

    private func hints(chatIsEmpty: Bool, scopePickerVisible: Bool, busy: Bool, hasRecords: Bool, hasAnswer: Bool)
        -> some View
    {
        let hints = AskScope.hints(
            chatIsEmpty: chatIsEmpty, scopePickerVisible: scopePickerVisible, busy: busy, hasRecords: hasRecords,
            hasAnswer: hasAnswer)
        return HStack(spacing: 16) {
            ForEach(hints, id: \.key) { hint($0.key, $0.label) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hints.map(\.spoken).joined(separator: " "))
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(Typeface.mono).foregroundStyle(Palette.ink)
            Text(label).font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
        }
    }
}

/// Left to right, wrapping to the next line when a chip does not fit.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}

/// A video in scope: a 32×18 capsule thumbnail and its title.
private struct VideoChip: View {
    let entry: Entry

    var body: some View {
        HStack(spacing: 6) {
            Thumbnail(entry: entry, width: 32, radius: 9)
            Text(entry.title)
                .font(Typeface.meta)
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
                .frame(maxWidth: 170, alignment: .leading)
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(Palette.raised, in: .capsule)
        .overlay(Capsule().strokeBorder(Palette.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.title)
    }
}
