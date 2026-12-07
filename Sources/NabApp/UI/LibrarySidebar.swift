import AppKit
import NabCore
import SwiftUI

/// The library's one timeline (T4.3): filter chips on top, then the threads by day, the open session first. A click
/// picks a row, ⌘-click and ⇧-click pick several, ↑↓ walk the list and ↩ starts asking.
struct LibrarySidebar: View {
    let model: LibraryModel
    @FocusState private var focused: Bool

    var body: some View {
        let sections = model.sections()
        let rows = ThreadNavigation.visible(sections, flipped: model.flipped)
        let marked = Set(model.marked(in: rows))
        let facts = SidebarFacts(model: model)
        VStack(spacing: 0) {
            FilterBar(model: model)
            if sections.isEmpty {
                Text(model.filter == .answers ? "No answers yet. Ask about something you nabbed." : "Nothing here.")
                    .font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.l)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(sections) { section in
                                SectionTitle(section: section, working: facts.working)
                                ForEach(section.rows) { row in
                                    rowViews(row, marked: marked, facts: facts)
                                }
                            }
                        }
                        .padding(.horizontal, Space.s)
                        .padding(.bottom, Space.s)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: model.cursor) { _, id in
                        guard let id else { return }
                        withAnimation(Motion.snap) { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .frame(width: LibraryMetrics.sidebarWidth)
        .libraryCell()
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { press in step(-1, press) }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { press in step(1, press) }
        .onKeyPress(.rightArrow) {
            model.expand(true)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            model.expand(false)
            return .handled
        }
        .onKeyPress(.return) {
            model.beginAsking()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Threads")
    }

    @ViewBuilder
    private func rowViews(_ row: ThreadRow, marked: Set<String>, facts: SidebarFacts) -> some View {
        let open = ThreadNavigation.isExpanded(row, flipped: model.flipped)
        SidebarRow(
            row: row, model: model, facts: facts, selected: marked.contains(row.id), expanded: open,
            pick: { gesture in
                focused = true
                model.select(row.id, gesture)
            })
        if open {
            ForEach(row.children) { child in
                SidebarRow(
                    row: child, model: model, facts: facts, selected: marked.contains(child.id), expanded: false,
                    indented: true,
                    pick: { gesture in
                        focused = true
                        model.select(child.id, gesture)
                    })
            }
        }
    }

    private func step(_ delta: Int, _ press: KeyPress) -> KeyPress.Result {
        // ⌘↑ and ⌥↑ are not ours.
        guard !press.modifiers.contains(.command), !press.modifiers.contains(.option) else { return .ignored }
        model.move(by: delta, extend: press.modifiers.contains(.shift))
        return .handled
    }
}

// MARK: What the rows say

/// What the rows need to know about chats and work in flight, read once per redraw of the list.
@MainActor
private struct SidebarFacts {
    struct ChatFact {
        let items: Set<String>
        let summaryOnly: Bool
    }
    let writing: [Set<String>]
    let unseen: [Set<String>]
    let chats: [ChatFact]
    let previews: [String: ChatPreview]
    /// Something is being read or written: the open session's dot is full.
    let working: Bool

    init(model: LibraryModel) {
        let assistant = model.assistant
        func items(_ chats: [String]) -> [Set<String>] {
            chats.compactMap { assistant.entryIDs(ofChat: $0) }.map(Set.init)
        }
        writing = items(assistant.writing)
        unseen = items(assistant.unseenChats)
        chats = assistant.conversations.filter { !$0.messages.isEmpty }.map { chat in
            ChatFact(
                items: Set(chat.entryIDs),
                summaryOnly: chat.messages.filter { $0.role == .user }.allSatisfy(\.isSummaryRequest))
        }
        previews = Dictionary(
            assistant.previews(entries: model.center.entries).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        working = model.center.inFlight > 0 || !assistant.writing.isEmpty
    }

    /// The most pressing thing to say about a row (T4.3).
    func status(of row: ThreadRow, entries: [Entry]) -> ThreadStatus {
        let covered = Set(row.entryIDs)
        func within(_ sets: [Set<String>]) -> Bool { sets.contains { $0.isSubset(of: covered) } }
        let mine = chats.filter { $0.items.isSubset(of: covered) }
        return ThreadStatus.resolve(
            reading: entries.count { $0.phase == .fetching || $0.phase == .saving },
            failed: entries.count { $0.phase == .failed }, writing: within(writing), unseen: within(unseen),
            answers: row.answers, summaryOnly: !mine.isEmpty && mine.allSatisfy(\.summaryOnly))
    }
}

// MARK: Header

private struct FilterBar: View {
    let model: LibraryModel

    var body: some View {
        let kinds = ThreadList.sources(in: model.center.entries)
        HStack(spacing: Space.xs) {
            FilterChip(title: "All", on: model.filter == .all) { model.filter = .all }
            FilterChip(title: "Answers", on: model.filter == .answers) { model.filter = .answers }
            if kinds.count > 1 || sourceKind != nil {
                MenuChip(title: sourceKind.map { SourceKind(rawValue: $0).displayName } ?? "Source") {
                    Button("All sources") { model.filter = .all }
                    Divider()
                    ForEach(kinds, id: \.self) { kind in
                        Button(SourceKind(rawValue: kind).displayName) { model.filter = .source(kind) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.m)
        .padding(.top, Space.m)
        .padding(.bottom, Space.s)
    }

    private var sourceKind: String? {
        if case .source(let kind) = model.filter { kind } else { nil }
    }
}

private struct FilterChip: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(on ? Typeface.label : Typeface.meta)
                .foregroundStyle(on ? Palette.onAccent : Palette.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: LibraryMetrics.chipHeight)
                .background(
                    on
                        ? (hovering ? Palette.accentHover : Palette.accent)
                        : hovering ? Palette.controlHover : Palette.control,
                    in: .capsule
                )
                .overlay(Capsule().strokeBorder(on ? Color.clear : Palette.controlBorder))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct SectionTitle: View {
    let section: DaySection
    let working: Bool

    var body: some View {
        HStack(spacing: Space.s) {
            Text(section.title).font(Typeface.label).foregroundStyle(Palette.inkTertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LibraryMetrics.rowPadding)
        .padding(.top, Space.m)
        .padding(.bottom, Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Row

private struct SidebarRow: View {
    let row: ThreadRow
    let model: LibraryModel
    let facts: SidebarFacts
    let selected: Bool
    let expanded: Bool
    var indented = false
    let pick: (SelectionGesture) -> Void
    @State private var hovering = false

    private var center: CaptureCenter { model.center }
    private var entries: [Entry] { row.entryIDs.compactMap { center.entry($0) } }
    private var openSession: Bool { row.kind == .session(open: true) }
    private var isSession: Bool {
        if case .session = row.kind { true } else { false }
    }

    var body: some View {
        let status = facts.status(of: row, entries: entries)
        HStack(alignment: .center, spacing: LibraryMetrics.rowGap) {
            thumbnails
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if openSession { SessionDot(working: facts.working) }
                    Text(title).font(Typeface.rowTitle).foregroundStyle(Palette.ink).lineLimit(1)
                        .truncationMode(.tail)
                }
                statusLine(status)
            }
            Spacer(minLength: 0)
            trailing(status)
        }
        .padding(LibraryMetrics.rowPadding)
        .padding(.leading, indented ? LibraryMetrics.childIndent : 0)
        .background(
            selected ? Palette.selected : (hovering ? Palette.hover : Color.clear),
            in: .rect(cornerRadius: Radius.row, style: .continuous)
        )
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.accentInk)
            }
        }
        .contentShape(.rect(cornerRadius: Radius.row, style: .continuous))
        .onTapGesture { pick(gesture) }
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .contextMenu { menu }
        .dragSource(row.kind == .item ? entries.first : nil, onMissing: center.noteMissing)
        .help(title)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityTitle(status))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { pick(.replace) }
        .id(row.id)
    }

    /// ⌘ picks several, ⇧ a range.
    private var gesture: SelectionGesture {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { return .toggle }
        if flags.contains(.shift) { return .extend }
        return .replace
    }

    // MARK: Parts

    private var title: String {
        switch row.kind {
        case .item: entries.first?.title ?? "Item"
        case .session(let open): open ? ThreadList.openTitle : "Session · \(row.entryIDs.count) items"
        case .chat: facts.previews[row.id]?.title ?? "Chat · \(row.entryIDs.count) items"
        }
    }

    private var thumbnails: some View {
        let width = LibraryMetrics.rowThumbWidth
        let depth = LibraryMetrics.stackDepth
        let shown = Array(entries.prefix(depth))
        return ZStack(alignment: .topLeading) {
            switch row.kind {
            case .item:
                if let entry = entries.first { Thumbnail(entry: entry, width: width) }
            case .session:
                // The first item in front, the others peeking out behind it to the right.
                ForEach(Array(shown.enumerated().reversed()), id: \.element.id) { index, entry in
                    Thumbnail(entry: entry, width: width)
                        .offset(x: CGFloat(index) * LibraryMetrics.stackOffset)
                }
            case .chat:
                RoundedRectangle(cornerRadius: Radius.thumbSmall, style: .continuous)
                    .fill(Palette.raised)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.thumbSmall, style: .continuous)
                            .strokeBorder(Palette.accentSoft)
                    )
                    .overlay {
                        Image(systemName: "sparkle").font(Typeface.icon).foregroundStyle(Palette.accentInk)
                    }
                    .frame(width: width, height: width * 9 / 16)
            }
        }
        .frame(
            width: width + CGFloat(depth - 1) * LibraryMetrics.stackOffset, height: width * 9 / 16,
            alignment: .topLeading
        )
        .accessibilityHidden(true)
    }

    /// The state first, then source, length and time.
    private func statusLine(_ status: ThreadStatus) -> some View {
        HStack(spacing: 5) {
            if let label = status.label {
                HStack(spacing: 5) {
                    statusGlyph(status)
                    Text(label)
                        .foregroundStyle(statusInk(status))
                        .lineLimit(1)
                        .fixedSize()
                }
                .layoutPriority(1)
            }
            if status != .failed(entries.count) || entries.isEmpty {
                Text(meta(status)).foregroundStyle(Palette.inkTertiary).lineLimit(1).truncationMode(.tail)
            }
        }
        .font(Typeface.meta)
    }

    @ViewBuilder private func statusGlyph(_ status: ThreadStatus) -> some View {
        switch status {
        case .reading: LimeSpinner(size: 9)
        case .writing: WritingDots()
        case .unseen: Circle().fill(Palette.accent).frame(width: 6, height: 6)
        case .answers: Image(systemName: "sparkle").font(Typeface.iconMicro).foregroundStyle(Palette.accentInk)
        case .failed, .none: EmptyView()
        }
    }

    private func statusInk(_ status: ThreadStatus) -> Color {
        switch status {
        case .failed: Palette.error
        case .reading, .writing: Palette.inkSecondary
        case .unseen: Palette.ink
        case .answers: Palette.accentInk
        case .none: Palette.inkTertiary
        }
    }

    /// "YouTube · 12:04 · 14:02": where it is from, how long, when.
    private func meta(_ status: ThreadStatus) -> String {
        let time = row.date.formatted(date: .omitted, time: .shortened)
        switch row.kind {
        case .item:
            guard let entry = entries.first else { return time }
            let length = entry.cardLine() ?? entry.durationText
            return [entry.source.displayName, length, time].filter { !$0.isEmpty }.joined(separator: " · ")
        case .session:
            return [RackText.count(Tally(entries)), time].joined(separator: " · ")
        case .chat:
            return ["Chat", RackText.count(Tally(entries)), time].joined(separator: " · ")
        }
    }

    private func accessibilityTitle(_ status: ThreadStatus) -> String {
        [title, status.label].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Right edge

    @ViewBuilder private func trailing(_ status: ThreadStatus) -> some View {
        if case .failed = status {
            RetryButton {
                for entry in entries where entry.phase == .failed { center.retry(entry.id) }
            }
        }
        if isSession {
            Button {
                withAnimation(Motion.snap) { model.flip(row) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(Typeface.iconMicro)
                    .foregroundStyle(Palette.inkTertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: LibraryMetrics.chevronWidth, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Hide the items" : "Show the items")
        }
    }

    // MARK: Menu

    @ViewBuilder private var menu: some View {
        let targets = model.targets(for: row)
        let ids = targets.flatMap(\.entryIDs)
        if targets.count == 1, row.kind == .item, let entry = entries.first {
            Button("Open on \(entry.source.displayName)") {
                // Only a record the player can play has a tab to bring forward; any other opens its page.
                if PlaybackRouter.canPlay(entryID: entry.id) {
                    PlaybackRouter.shared.openInBrowser(entryID: entry.id)
                } else {
                    NSWorkspace.shared.open(entry.url)
                }
            }
            Button("Copy Link") { Pasteboard.copy(entry.url.absoluteString) }
        }
        Button("Copy context") { model.copy(ids) }
        if targets.count == 1, row.kind != .chat {
            Button(entries.contains { $0.phase == .failed } ? "Try Again" : "Fetch again") {
                for entry in entries { center.retry(entry.id) }
            }
        }
        if targets.contains(where: { $0.kind != .chat }) {
            Divider()
            Button(removeTitle(targets), role: .destructive) { model.remove(rows: targets.filter { $0.kind != .chat }) }
        }
    }

    private func removeTitle(_ targets: [ThreadRow]) -> String {
        let count = Set(targets.filter { $0.kind != .chat }.flatMap(\.entryIDs)).count
        return count > 1 ? "Remove \(count) items from Library" : "Remove from Library"
    }
}

/// "Retry" on a row that could not be read.
private struct RetryButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("Retry")
                .font(Typeface.label)
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 10)
                .frame(height: LibraryMetrics.chipHeight)
                .background(hovering ? Palette.selected : Palette.raised, in: .capsule)
                .overlay(Capsule().strokeBorder(Palette.error.opacity(0.6)))
                .contentShape(.capsule)
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help("Read it again")
        .accessibilityLabel("Retry")
    }
}

/// The open session's dot: full while work is going on, a ring otherwise (U-6).
private struct SessionDot: View {
    let working: Bool

    var body: some View {
        ZStack {
            if working {
                Circle().fill(Palette.accent)
            } else {
                Circle().strokeBorder(Palette.inkTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 7, height: 7)
        .accessibilityLabel(working ? "Working" : "Open")
    }
}

/// Three small dots that pulse in turn, while an answer is written.
private struct WritingDots: View {
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 4, height: 4)
                    .pulsing(low: 0.25, duration: 0.55, delay: Double(index) * 0.18)
            }
        }
        .accessibilityHidden(true)
    }
}
