import AppKit
import NabAI
import NabCore
import SwiftUI

/// The page of a thread (T4.4): one record or several, with the chat that belongs to them. A header on top, then one
/// body: the Answer, or for one record its Transcript (its Photos for a photo or clip).
struct ThreadPage: View {
    let ids: [String]
    let model: LibraryModel
    @State private var mode: ThreadMode
    /// ⌘F on the Answer of one record asks the transcript to take the keyboard once it is on screen.
    @State private var pendingFind = false
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(ids: [String], model: LibraryModel) {
        self.ids = ids
        self.model = model
        let entry = ids.count == 1 ? model.center.entry(ids[0]) : nil
        _mode = State(
            initialValue: ThreadModeRule.opening(
                count: ids.count, isMedia: entry?.capture?.isMedia == true,
                hasAnswer: Self.hasAnswer(ids, model), focus: model.openFocus))
    }

    private static func hasAnswer(_ ids: [String], _ model: LibraryModel) -> Bool {
        !(model.assistant.conversation(ids)?.messages.isEmpty ?? true)
    }

    private var assistant: Assistant { model.assistant }
    private var chat: Conversation? { assistant.conversation(ids) }
    private var hasAnswer: Bool { Self.hasAnswer(ids, model) }
    private var single: Entry? { ids.count == 1 ? model.center.entry(ids[0]) : nil }
    private var isMedia: Bool { single?.capture?.isMedia == true }
    private var entries: [Entry] { ids.compactMap { model.center.entry($0) } }
    private var ready: [Entry] { entries.filter { $0.capture != nil } }
    private var choices: [ThreadMode] { ThreadModeRule.choices(count: ids.count, isMedia: isMedia) }
    /// The mode of the record itself, the one the header offers next to the Answer.
    private var own: ThreadMode { isMedia ? .photos : .transcript }
    private var motion: Animation { Motion.resolved(Motion.snap, reduceMotion: reduceMotion) }

    var body: some View {
        VStack(spacing: Space.s) {
            header
            ZStack { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: mode, initial: true) { _, mode in
            model.pageMode = (Conversation.id(for: ids), mode)
            UIProbe.state("thread", " mode=\(mode) items=\(ids.count) first=\(ids.first ?? "") title=\(title)")
        }
        // A request to open this very thread again, now with a focus.
        .onChange(of: model.openFocus) { _, focus in
            guard let focus else { return }
            show(ThreadModeRule.opening(count: ids.count, isMedia: isMedia, hasAnswer: hasAnswer, focus: focus))
        }
        .onChange(of: model.focus) { _, focus in
            guard let focus, focus.page, ids.count == 1, focus.entryID == ids[0] else { return }
            show(own)
        }
        .onChange(of: model.modeRequest) { _, request in
            if let request, choices.contains(request.mode) { show(request.mode) }
        }
        .onChange(of: model.answerRequest) { showAnswer() }
        .onChange(of: model.findRequest) {
            guard ids.count == 1, mode == .answer, !isMedia, single?.capture?.transcript != nil else { return }
            pendingFind = true
            show(.transcript)
        }
        // A record that turns out to be photos or clips (the capture arrives after the page does).
        .onChange(of: isMedia) { _, media in
            if media, mode == .transcript { show(.photos) } else if !media, mode == .photos { show(.transcript) }
        }
    }

    private func show(_ next: ThreadMode) {
        let mode = ids.count == 1 ? next : .answer
        guard mode != self.mode else { return }
        withAnimation(motion) { self.mode = mode }
    }

    /// Summarize or Open answer: the Answer takes over, and a record with no answer yet starts its summary (the Answer's
    /// own Summarize asks which AI to use first when none is set up).
    private func showAnswer() {
        let needsSummary = !hasAnswer && !ready.isEmpty
        show(.answer)
        if needsSummary, !assistant.needsProviderChoice { Task { await assistant.summarizeIfNew(ids) } }
    }

    // MARK: Body

    @ViewBuilder private var content: some View {
        if ids.count == 1, let entry = single, mode != .answer {
            RecordBody(entry: entry, model: model, pendingFind: $pendingFind)
                .id(entry.id)
                .transition(.page)
        } else if ids.count == 1, single == nil {
            Text("This item is no longer in the library.")
                .font(Typeface.meta)
                .foregroundStyle(Palette.inkTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            AnswerBody(ids: ids, model: model).transition(.page)
        }
    }

    // MARK: Header

    private var isOpenSession: Bool {
        guard ids.count > 1, let session = model.center.sessionID else { return false }
        let members = Set(model.center.entries.filter { $0.sessionID == session }.map(\.id))
        return members == Set(ids)
    }

    private var isSession: Bool {
        ids.count > 1 && SessionGrouping.groups(model.center.entries).contains { Set($0.entryIDs) == Set(ids) }
    }

    private var counted: String { RackText.count(Tally(entries)) }

    private var title: String {
        let question = chat?.messages.first { $0.role == .user }.map {
            $0.isSummaryRequest
                ? ChatPreview.summaryTitle(firstName: entries.first?.title, count: ids.count, counted: counted)
                : $0.text
        }
        return ThreadText.title(
            count: ids.count, itemTitle: single?.title, isOpenSession: isOpenSession,
            isSession: ids.count > 1 && !isOpenSession && isSession, firstQuestion: question, counted: counted)
    }

    private var meta: String {
        if let entry = single { return Self.meta(of: entry, model: model) }
        var parts = [counted]
        if isOpenSession, let start = entries.map(\.addedAt).min() {
            parts.append("since " + start.formatted(date: .omitted, time: .shortened))
        } else if let first = chat?.messages.first {
            parts.append(ChatStamp.string(for: first.date))
        }
        return parts.joined(separator: " · ")
    }

    private static func meta(of entry: Entry, model: LibraryModel) -> String {
        let capture = entry.capture
        switch entry.phase {
        case .fetching: return "Fetching…"
        case .saving:
            if capture?.isMedia != true { return "Fetching…" }
            return capture.flatMap { RackText.kindLine($0, saving: model.center.savingProgress[entry.id]) } ?? ""
        case .failed: return entry.failure ?? "Could not be read"
        case .ready where capture?.isMedia == true:
            return [capture?.author, capture.flatMap { RackText.kindLine($0) }].compactMap { $0 }.joined(
                separator: " · ")
        case .ready:
            let fetched = "fetched " + entry.addedAt.formatted(date: .omitted, time: .shortened)
            return [capture?.author, fetched].compactMap { $0 }.joined(separator: " · ")
        }
    }

    private var failed: Bool { single?.phase == .failed }

    private var header: some View {
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typeface.title)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
                if !meta.isEmpty {
                    Text(meta)
                        .font(Typeface.meta)
                        .foregroundStyle(failed ? Palette.error : Palette.inkTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Space.m)
            inChats
            if !choices.isEmpty {
                SegmentedPicker(choices.map { (value: $0, title: $0.title) }, selection: modeBinding)
            }
            if mode != .answer, single != nil, !ready.isEmpty {
                NabButton(ThreadModeRule.answerButton(hasAnswer: hasAnswer), kind: .primary, action: showAnswer)
            }
            actions
            overflow
        }
        .padding(.horizontal, Space.l)
        .frame(height: 48)
    }

    private var modeBinding: Binding<ThreadMode> {
        Binding(get: { mode }, set: { show($0) })
    }

    /// "In 3 chats ▾": the chats across other records that mention this one.
    @ViewBuilder private var inChats: some View {
        if let entry = single {
            let found = ThreadText.chats(mentioning: entry.id, in: assistant.conversations)
            if !found.isEmpty {
                MenuChip(title: ThreadText.inChats(found.count)) {
                    ForEach(found) { chat in
                        Button(Self.chatLabel(chat, model: model)) {
                            model.open(.thread(chat.entryIDs), focus: .answer)
                        }
                    }
                }
                .help("Chats across this record and others")
            }
        }
    }

    private static func chatLabel(_ chat: Conversation, model: LibraryModel) -> String {
        let counted = RackText.count(Tally(chat.entryIDs.compactMap { model.center.entry($0) }))
        return "\(counted) · \(ChatStamp.string(for: chat.updatedAt))"
    }

    /// The window's own shortcut sits on the button; the global ones (End session) do not (U-16).
    @ViewBuilder private var actions: some View {
        if failed, let entry = single {
            NabButton("Try again", kind: .primary) { model.center.retry(entry.id) }
        } else if !ready.isEmpty {
            if isOpenSession {
                NabButton("End session", kind: .ghost) { model.center.closeSession(announce: true) }
                    .help("Close this session; the next nab starts a new one")
            }
            NabButton(copyTitle, shortcut: "⇧⌘C", action: copyContext)
                .help(isMedia ? "Copy the photos and clips as files (⇧⌘C)" : "Copy the context pack (⇧⌘C)")
        }
    }

    private var copyTitle: String {
        if copied { return "Copied" }
        return isOpenSession ? "Copy all" : "Copy context"
    }

    private func copyContext() {
        guard model.center.copy(ready) != nil else { return }
        withAnimation(Motion.snap) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(Motion.settle) { copied = false }
        }
    }

    private var overflow: some View {
        Menu {
            if let entry = single {
                Button(RecordActions.openLabel(sourceName: entry.source.displayName)) { open(entry) }
                if isMedia {
                    Button("Show in Finder") { showInFinder(entry) }
                } else if !failed {
                    Button("Export…", action: model.export).disabled(ready.isEmpty)
                }
                if !failed { Button("Fetch again") { model.center.retry(entry.id) } }
            } else {
                Button("Export…", action: model.export).disabled(ready.isEmpty)
            }
            Divider()
            Button("Copy chat", action: model.copyChat).disabled(!hasAnswer)
            Button("Clear chat") { assistant.clear(ids) }
                .disabled(!hasAnswer || assistant.isStreaming(ids))
            Divider()
            Button("Remove from Library", role: .destructive, action: model.removeMarked)
        } label: {
            Image(systemName: "ellipsis")
                .font(Typeface.icon)
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: 30, height: 30)
                .background(Palette.control, in: .rect(cornerRadius: Radius.row, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.controlBorder)
                )
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More actions")
    }

    /// A video opens on its source in the browser tab the player knows; anything else opens its page.
    private func open(_ entry: Entry) {
        if PlaybackRouter.canPlay(entryID: entry.id) {
            PlaybackRouter.shared.openInBrowser(entryID: entry.id)
        } else {
            NSWorkspace.shared.open(entry.capture?.url ?? entry.url)
        }
    }

    private func showInFinder(_ entry: Entry) {
        guard let capture = entry.capture else { return }
        let files = RecordActions.finderFiles(capture)
        guard !files.isEmpty else { return model.center.noteMissing([entry]) }
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }
}

// MARK: Answer

/// The Answer: the sources on top when there are several, the chat below, and a transcript drawer on the right that
/// opens from a source card or a citation.
private struct AnswerBody: View {
    let ids: [String]
    let model: LibraryModel
    @State private var drawerID: String?
    /// The citation that opened the drawer; nil when a source card did.
    @State private var drawerFocus: LibraryModel.Focus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The drawer's motion, a short fade with Reduce Motion on.
    private var drawerMotion: Animation { Motion.resolved(Motion.settle, reduceMotion: reduceMotion) }

    /// Items in the order the chat numbers them.
    private var orderedIDs: [String] { model.assistant.conversation(ids)?.entryIDs ?? ids }

    private var entries: [Entry] { orderedIDs.compactMap { model.center.entry($0) } }

    /// Ready items, which are the ones citations number.
    private var numbered: [Entry] { entries.filter { $0.capture != nil } }

    var body: some View {
        HStack(spacing: Space.s) {
            VStack(spacing: 0) {
                if ids.count > 1 {
                    SourcesStrip(
                        entries: entries, numbered: numbered, selected: drawerID,
                        saving: { model.center.savingProgress[$0] }, missing: model.center.noteMissing
                    ) { entry in
                        withAnimation(drawerMotion) {
                            drawerID = entry.id
                            drawerFocus = nil
                        }
                    }
                }
                ChatView(entryIDs: ids, model: model, activeCitation: activeCitation)
            }
            .frame(maxWidth: .infinity)
            .libraryCell(reading: true)
            if let drawerID, let entry = model.center.entry(drawerID) {
                TranscriptDrawer(
                    entry: entry, number: numbered.firstIndex { $0.id == drawerID }.map { $0 + 1 }, model: model,
                    focus: drawerFocus, onClose: closeDrawer
                )
                .id(drawerID)
                .transition(.drawer)
            }
        }
        .clipShape(.rect)
        .onChange(of: drawerID, initial: true) { _, id in
            model.drawerOpen = id != nil
            UIProbe.state("drawer", " entry=\(id ?? "none")")
        }
        .onDisappear { model.drawerOpen = false }
        .onChange(of: model.transcriptRequest) {
            // ⌘T: the first source's transcript, or close the drawer that is open.
            if drawerID != nil {
                closeDrawer()
            } else if let first = orderedIDs.first {
                withAnimation(drawerMotion) {
                    drawerID = first
                    drawerFocus = nil
                }
            }
        }
        .onChange(of: model.focus, initial: true) { _, focus in
            // A moment asked for by opening the record's page belongs to its Transcript, not to this drawer.
            guard let focus, orderedIDs.contains(focus.entryID), !(focus.page && ids.count == 1) else { return }
            withAnimation(drawerMotion) {
                drawerID = focus.entryID
                drawerFocus = focus
            }
        }
        .background {
            // Esc closes the drawer, unless the search palette is open and wants it first.
            if drawerID != nil, model.searchQuery == nil {
                Button("Close transcript", action: closeDrawer)
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    private func closeDrawer() {
        withAnimation(drawerMotion) {
            drawerID = nil
            drawerFocus = nil
        }
    }

    /// The citation that matches the passage lit in the drawer, so its chip in the thread is filled.
    private var activeCitation: Citation? {
        guard let focus = drawerFocus, drawerID == focus.entryID,
            let index = numbered.firstIndex(where: { $0.id == focus.entryID })
        else { return nil }
        return Citation(video: index + 1, seconds: focus.seconds)
    }
}

/// "Sources · 3": one card per item.
private struct SourcesStrip: View {
    let entries: [Entry]
    let numbered: [Entry]
    let selected: String?
    let saving: (String) -> Double?
    let missing: ([Entry]) -> Void
    let open: (Entry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text("Sources · \(entries.count)").font(Typeface.label).foregroundStyle(Palette.inkTertiary)
                Spacer(minLength: Space.s)
            }
            GeometryReader { proxy in
                let width = max(
                    200, (proxy.size.width - CGFloat(entries.count - 1) * 10) / CGFloat(max(entries.count, 1)))
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(entries) { entry in
                            SourceCard(
                                entry: entry, number: numbered.firstIndex { $0.id == entry.id }.map { $0 + 1 },
                                on: selected == entry.id, saving: saving(entry.id), missing: missing
                            ) { open(entry) }
                            .frame(width: width)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            .frame(height: 56)
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.s)
        .padding(.bottom, Space.l)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}

private struct SourceCard: View {
    let entry: Entry
    let number: Int?
    let on: Bool
    var saving: Double?
    let missing: ([Entry]) -> Void
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Thumbnail(entry: entry, width: 72, badge: number.map { .index($0) })
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(Typeface.rowTitle)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(detail).font(Typeface.meta).foregroundStyle(Palette.inkTertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                on ? Palette.selected : (hovering ? Palette.hover : Palette.raised),
                in: .rect(cornerRadius: Radius.rowCard, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.rowCard, style: .continuous).strokeBorder(
                    on ? Palette.accentInk : Palette.line)
            )
            .contentShape(.rect(cornerRadius: Radius.rowCard, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .dragSource(entry, onMissing: missing)
        .accessibilityLabel(
            showsMedia ? "Show the photos and clips of \(entry.title)" : "Open the transcript of \(entry.title)"
        )
        .help(showsMedia ? "Show the photos and clips" : "Show the transcript")
    }

    /// A photo or clip record opens its gallery in the drawer, not a transcript.
    private var showsMedia: Bool { entry.capture?.isMedia == true }

    private var detail: String {
        if let line = entry.cardLine(saving: saving) { return line }
        switch entry.phase {
        case .fetching, .saving: return "Fetching…"
        case .failed: return entry.failure ?? "Could not be read"
        case .ready:
            let language = entry.capture?.transcript.map { $0.languageName ?? $0.languageCode } ?? "No captions"
            return [entry.durationText, language].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
}
