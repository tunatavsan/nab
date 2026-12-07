import AppKit
import NabCore
import SwiftUI

/// The library window. Nab is a menu bar app; while this window is open it also takes a Dock icon
/// and a place in ⌘Tab, and gives them back when the window closes.
@MainActor
final class LibraryWindowController: NSObject, NSWindowDelegate {
    static let windowID = NSUserInterfaceItemIdentifier("NabLibrary")
    private let window: NSWindow
    private let model: LibraryModel

    init(center: CaptureCenter, assistant: Assistant) {
        model = LibraryModel(center: center, assistant: assistant)
        let host = NSHostingController(rootView: LibraryView(model: model))
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = []
        window = NSWindow(contentViewController: host)
        super.init()
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = NSSize(width: LibraryMetrics.minWidth, height: LibraryMetrics.minHeight)
        window.toolbarStyle = .unified
        window.title = "Nab"
        window.titleVisibility = .hidden
        // The window itself is clear: the glass ground inside it is what the desktop shows through.
        window.isOpaque = false
        window.backgroundColor = .clear
        // The titlebar draws no material of its own, so the ground runs unbroken from top to bottom.
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("NabLibrary")
        window.identifier = Self.windowID
        window.delegate = self
        // The size and place the person left it at come back; a first run gets the default size, kept inside the screen.
        let screen = window.screen ?? NSScreen.main
        if window.setFrameUsingName("NabLibrary") {
            window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
        } else {
            let room =
                screen?.visibleFrame.size
                ?? NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            window.setContentSize(
                NSSize(
                    width: min(LibraryMetrics.defaultWidth, room.width),
                    height: min(LibraryMetrics.defaultHeight, room.height)))
            window.center()
        }
        reportSize()
        center.libraryIsFront = { [weak self] in self?.window.isKeyWindow == true }
    }

    /// The window is on screen with the chat's page.
    func shows(chat: String) -> Bool { window.isVisible && model.shownChat == chat }

    /// Brings the window forward. One id opens that item, several (or `chat`) open their chat.
    func show(select ids: [String], chat: Bool = false) {
        model.apply(.show(select: ids, chat: chat))
        bringForward()
    }

    /// A `nab://library` link: `?id=<entry>` opens an item, `?session=current` the open session's chat, a bare link
    /// only brings the window forward.
    func open(link url: URL) {
        guard
            let request = LibraryOpen.link(
                url, currentSession: model.currentSessionIDs(), firstThread: model.firstThreadIDs())
        else { return }
        model.apply(request)
        bringForward()
    }

    func open(_ citation: Citation) { model.open(citation) }

    /// Opens a video's page with its transcript at `seconds`.
    func showVideo(_ id: String, at seconds: TimeInterval) {
        guard let entry = model.center.entry(id) else { return }
        model.open(entry, at: seconds)
        bringForward()
    }

    /// What "Ask in floating window" under an answer does; the app delegate sets it.
    var askInWindow: (([String]) -> Void)? {
        get { model.askInWindow }
        set { model.askInWindow = newValue }
    }

    func showSettings() {
        model.go(.settings)
        bringForward()
    }

    func showWelcome() {
        model.go(.welcome)
        bringForward()
    }

    /// Opens the chat page of the capture session that is open now, or the first thread when there is none.
    func showCurrentSession() {
        let ids = model.currentSessionIDs()
        model.apply(
            ids.isEmpty
                ? LibraryOpen(legacy: .home, firstThread: model.firstThreadIDs()) : .show(select: ids, chat: true))
        bringForward()
    }

    /// "All ›" in the menu panel's Answers cell: the thread list filtered to chats with answers.
    func showAnswers() {
        model.filter = .answers
        UIProbe.log("library filter=answers")
        bringForward()
    }

    func showSearch(query: String) {
        model.searchQuery = query
        bringForward()
    }

    // MARK: Library menu

    /// Whether a Library menu item is on: the window must be the one in front, and the command must have something to
    /// act on.
    func canPerform(_ command: LibraryCommand) -> Bool {
        guard window.isKeyWindow else { return false }
        // ⌘⌫ belongs to the text field while one is being edited.
        if command == .remove, window.firstResponder is NSText { return false }
        return model.canPerform(command)
    }

    func perform(_ command: LibraryCommand) {
        guard window.isKeyWindow else { return }
        UIProbe.log("command=\(command.name)")
        model.perform(command)
    }

    #if DEBUG
        /// `NAB_OPEN`'s `lib:<name>` steps. `jump:<seconds>` scrolls the open video's transcript to that moment;
        /// `select:<id>` picks a row as a click does (a row id or an item id); `multi:<id>,<id>` picks several as ⌘-clicks
        /// do; `move:down|up|shiftdown|shiftup` is an arrow key; `return` is ↩; `cmd:<name>` is a Library menu command;
        /// `size:<w>x<h>` sets the content size of the window; `palette:<key>` drives the ⌘K palette; `remove:<id>`,
        /// `clear:<chat>` and `undo` drive a removal.
        func simulate(_ name: String) {
            let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
            let argument = parts.count > 1 ? parts[1] : ""
            switch parts.first ?? "" {
            case "jump":
                if let seconds = Double(argument), case .thread(let ids) = model.route, let id = ids.first {
                    model.jump(to: id, at: seconds)
                } else {
                    UIProbe.log("hook unknown=lib:\(name)")
                }
            case "at":
                // `at:<id>@<seconds>`: opens the record's page at that moment, as a palette hit or a timecode does.
                let target = argument.split(separator: "@", maxSplits: 1).map(String.init)
                if target.count == 2, let seconds = Double(target[1]), let entry = model.center.entry(target[0]) {
                    model.open(entry, at: seconds)
                } else {
                    UIProbe.log("hook unknown=lib:\(name)")
                }
            case "mode":
                // `mode:answer|transcript|photos`: the header's switch.
                if let mode = ThreadMode.allCases.first(where: { "\($0)" == argument }) {
                    model.modeRequest = LibraryModel.ModeRequest(mode: mode)
                } else {
                    UIProbe.log("hook unknown=lib:\(name)")
                }
            case "answer": model.answerRequest += 1
            case "timeline":
                // `timeline:<0…1>`: a click that far along the open record's timeline.
                NotificationCenter.default.post(name: RecordBody.timelineProbe, object: Double(argument))
            case "select": model.simulateSelect(argument)
            case "multi": model.simulateMulti(argument.split(separator: ",").map(String.init))
            case "move":
                switch argument {
                case "down": model.move(by: 1)
                case "up": model.move(by: -1)
                case "shiftdown": model.move(by: 1, extend: true)
                case "shiftup": model.move(by: -1, extend: true)
                default: UIProbe.log("hook unknown=lib:\(name)")
                }
            case "return": model.beginAsking()
            case "cmd":
                if let command = LibraryCommand.allCases.first(where: { $0.name == argument }) {
                    UIProbe.log("command=\(command.name)")
                    model.perform(command)
                } else {
                    UIProbe.log("hook unknown=lib:\(name)")
                }
            case "size":
                let sides = argument.split(separator: "x").compactMap { Double($0) }
                guard sides.count == 2 else { return UIProbe.log("hook unknown=lib:\(name)") }
                let top = window.frame.maxY
                window.setContentSize(NSSize(width: sides[0], height: sides[1]))
                var frame = window.frame
                frame.origin.y = top - frame.height
                window.setFrame(frame, display: true)
                reportSize()
            case "palette":
                // The ⌘K palette's keys without a keyboard: `palette:select:<n>`, `palette:showall:<group>`,
                // `palette:return`, `palette:cmdreturn`.
                NotificationCenter.default.post(name: SearchPalette.probeNotice, object: argument)
            case "remove":
                if let entry = model.center.entry(argument) { model.remove(entry) }
            case "clear":
                model.assistant.clear(
                    argument.hasPrefix("pack:")
                        ? argument.dropFirst(5).split(separator: "+").map(String.init) : [argument])
            case "undo": model.center.undoRemoval()
            default: UIProbe.log("hook unknown=lib:\(name)")
            }
        }
    #endif

    private func bringForward() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        // Nab may be refused activation while a browser is in front (macOS cooperative activation); the window still
        // has to come forward.
        window.orderFrontRegardless()
        NSApp.activate()
    }

    /// `window size=<w>x<h>` (the content area, in points) whenever it changes.
    private func reportSize() {
        let size = window.contentLayoutRect.size
        UIProbe.state("window", " size=\(Int(size.width.rounded()))x\(Int(size.height.rounded()))")
    }

    func windowDidResize(_ notification: Notification) { reportSize() }

    func windowDidEnterFullScreen(_ notification: Notification) { UIProbe.log("window fullscreen=true") }

    func windowDidExitFullScreen(_ notification: Notification) { UIProbe.log("window fullscreen=false") }

    func windowWillClose(_ notification: Notification) {
        DockPresence.update(closing: window)
        // Closing the window ends the wait for Undo: what is removed goes from the disk now (T4.6).
        Task { [model] in
            await model.assistant.flushRemovals()
            await model.center.flushRemovals()
        }
    }
}

@MainActor
enum DockPresence {
    /// Nab keeps a Dock icon only while one of its windows is open.
    static func update(closing: NSWindow? = nil) {
        let open = NSApp.windows.contains {
            $0 !== closing && $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled)
        }
        NSApp.setActivationPolicy(open ? .regular : .accessory)
    }
}

/// What the Library menu does (T4.5). The menu is built from this list, so the window has one place that names its
/// actions and their keys.
enum LibraryCommand: Int, CaseIterable {
    case ask, copyContext, showTranscript, find, remove, back, forward, toggleSidebar, search

    var title: String {
        switch self {
        case .ask: "Ask"
        case .copyContext: "Copy Context"
        case .showTranscript: "Show Transcript"
        case .find: "Find"
        case .remove: "Remove"
        case .back: "Back"
        case .forward: "Forward"
        case .toggleSidebar: "Toggle Sidebar"
        case .search: "Search"
        }
    }

    /// The name a debug hook and the log use.
    var name: String {
        switch self {
        case .ask: "ask"
        case .copyContext: "copy"
        case .showTranscript: "transcript"
        case .find: "find"
        case .remove: "remove"
        case .back: "back"
        case .forward: "forward"
        case .toggleSidebar: "sidebar"
        case .search: "search"
        }
    }

    var key: String {
        switch self {
        case .ask: "j"
        case .copyContext: "c"
        case .showTranscript: "t"
        case .find: "f"
        case .remove: "\u{8}"
        case .back: "["
        case .forward: "]"
        case .toggleSidebar: "s"
        case .search: "k"
        }
    }

    var modifiers: NSEvent.ModifierFlags {
        switch self {
        case .copyContext: [.command, .shift]
        case .toggleSidebar: [.command, .control]
        default: .command
        }
    }

    /// "Ask ⌘J", for the log.
    var label: String {
        var symbols = ""
        if modifiers.contains(.control) { symbols += "⌃" }
        if modifiers.contains(.option) { symbols += "⌥" }
        if modifiers.contains(.shift) { symbols += "⇧" }
        if modifiers.contains(.command) { symbols += "⌘" }
        return "\(title) \(symbols)\(key == "\u{8}" ? "⌫" : key.uppercased())"
    }
}

@MainActor
@Observable
final class LibraryModel {
    let center: CaptureCenter
    let assistant: Assistant

    /// `.thread([])` is "nothing chosen yet": the first thread of the list takes its place once there is one.
    private(set) var route = Route.thread([]) {
        // A page that shows a chat shows its answer: it is seen (T2.2).
        didSet { if let chat = shownChat { assistant.markSeen(chat) } }
    }
    /// How the page was asked to open (T4.1). Not part of the route; a page that opens on the answer reads it once.
    private(set) var openFocus: ThreadFocus?
    /// Whether a chat page that opens takes the keyboard for its composer. A row picked in the sidebar leaves the
    /// keyboard with the sidebar, so the arrow keys keep walking the list.
    private(set) var composerOnOpen = true
    /// Each count asks the page that listens to act: ↩ and ⌘J focus the composer, ⌘F finds in the transcript, ⌘T opens
    /// or closes the transcript drawer.
    var composerToken = 0
    var findRequest = 0
    var transcriptRequest = 0
    /// The welcome's current step, kept here so a trip to Settings and back lands on the same step.
    var welcomeStep = 0
    private(set) var backStack: [Route] = []
    private(set) var forwardStack: [Route] = []
    /// The ⌘K palette's text; nil while the palette is closed.
    var searchQuery: String?

    // The sidebar.
    var filter = ThreadFilter.all
    private(set) var selection = ThreadSelection()
    /// The row the arrow keys move from.
    private(set) var cursor: String?
    /// Sessions whose open or closed state the person flipped (`ThreadNavigation.isExpanded`).
    var flipped: Set<String> = []
    var sidebarWanted = true
    /// A transcript drawer is open on the page; set by the page.
    var drawerOpen = false
    var windowWidth = Double(LibraryMetrics.defaultWidth)

    /// A transcript moment to scroll to; `token` makes a repeated click scroll again.
    struct Focus: Equatable {
        let entryID: String
        let seconds: TimeInterval
        /// The moment was asked for by opening the record's page (not by a citation inside a chat), so a record that
        /// shows its answer switches to its transcript for it.
        var page = false
        let token = UUID()
    }
    var focus: Focus?
    /// Asks the thread page to show a mode (the header's switch; a debug hook uses it too).
    struct ModeRequest: Equatable {
        let mode: ThreadMode
        let token = UUID()
    }
    var modeRequest: ModeRequest?
    /// The mode the thread page of `chat` shows now; set by the page, so ↩ and ⌘J know whether the composer is there.
    var pageMode: (chat: String, mode: ThreadMode)?
    /// Counts presses of the page's Summarize / Open answer button asked from outside (a debug hook).
    var answerRequest = 0
    /// Opens the floating AI window on these videos; set by the app delegate.
    @ObservationIgnored var askInWindow: (([String]) -> Void)?

    init(center: CaptureCenter, assistant: Assistant) {
        self.center = center
        self.assistant = assistant
    }

    // MARK: Opening

    /// Opens `next`, keeping where it came from for Back. The same route again changes nothing, except that a new
    /// focus changes how its page opens.
    func open(_ next: Route, focus: ThreadFocus? = nil, composer: Bool = true, keepSelection: Bool = false) {
        let moved = next != route
        guard moved || (focus != nil && focus != openFocus) else { return }
        if moved {
            if route != .thread([]) { backStack.append(route) }
            forwardStack.removeAll()
            route = next
        }
        arrive(focus: focus, composer: composer, keepSelection: keepSelection)
    }

    /// Done or Skip on the welcome page: back to where it was opened from, else the first thread; with an empty library
    /// the window shows its empty view again.
    func leaveWelcome() {
        guard route == .welcome else { return }
        if !backStack.isEmpty { return goBack() }
        replace(.thread(firstThreadIDs() ?? []))
    }

    /// Takes the place of the current route without a step in the history: the first thread when none is chosen, the
    /// neighbor of a removed one.
    private func replace(_ next: Route) {
        guard next != route else { return }
        route = next
        arrive(focus: nil, composer: false, keepSelection: false)
    }

    private func arrive(focus: ThreadFocus?, composer: Bool, keepSelection: Bool) {
        openFocus = focus
        composerOnOpen = composer
        // A page reads `focus` when it appears, so a moment from an earlier visit must not scroll the next one.
        self.focus = nil
        if !keepSelection {
            selection = ThreadSelection()
            cursor = nil
        }
        logRoute()
    }

    private func logRoute() {
        func ids(_ ids: [String]) -> String { ids.joined(separator: ",") }
        let route =
            switch route {
            case .thread(let list): "thread(\(ids(list)))"
            case .selection(let list): "selection(\(ids(list)))"
            case .settings: "settings"
            case .welcome: "welcome"
            }
        let focus =
            switch openFocus {
            case nil: "none"
            case .answer: "answer"
            case .transcript(let at): at.map { "transcript@\($0)" } ?? "transcript"
            }
        UIProbe.log("route=\(route) focus=\(focus)")
    }

    /// Opens what a request asks for; a request without a route only brings the window forward.
    func apply(_ request: LibraryOpen) {
        guard let route = request.route else { return }
        searchQuery = nil
        open(route, focus: request.focus)
    }

    /// The routes before the single timeline, for the pages that still name them.
    func go(_ legacy: LegacyRoute) {
        if case .session(let ids) = legacy {
            // A session page is the chat page.
            guard !ids.isEmpty else { return }
            return open(.thread(ids), focus: .answer)
        }
        apply(LibraryOpen(legacy: legacy, firstThread: firstThreadIDs()))
    }

    /// The chat the current page shows, if it shows one.
    var shownChat: String? {
        if case .thread(let ids) = route, !ids.isEmpty { return Conversation.id(for: ids) }
        return nil
    }

    /// Whether the right pane shows the answer of the thread (several items always do; one item does in its Answer
    /// mode).
    var showsChat: Bool {
        guard case .thread(let ids) = route, !ids.isEmpty else { return false }
        return ids.count > 1 || (pageMode?.chat == Conversation.id(for: ids) && pageMode?.mode == .answer)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(route)
        route = previous
        arrive(focus: nil, composer: false, keepSelection: false)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(route)
        route = next
        arrive(focus: nil, composer: false, keepSelection: false)
    }

    /// The items the current page is about.
    var currentIDs: [String] {
        switch route {
        case .thread(let ids), .selection(let ids): ids
        case .settings, .welcome: []
        }
    }

    func jump(to entryID: String, at seconds: TimeInterval, page: Bool = false) {
        focus = Focus(entryID: entryID, seconds: seconds, page: page)
    }

    /// Follows a timecode link from a chat: the video plays through the router. With ⌘ held the transcript opens
    /// at that moment instead, on the video's page.
    func open(_ citation: Citation) {
        // The number is the record's place in the chat, as the pack numbered it; one that cannot be read is skipped
        // there and resolves to nothing here (A-11).
        let ids = assistant.conversation(currentIDs)?.entryIDs ?? currentIDs
        guard
            let id = PackNumbering.entryID(
                forVideo: citation.video, in: ids, readable: { [center] in center.entry($0)?.capture != nil }),
            let video = center.entry(id)
        else { return }
        if NSEvent.modifierFlags.contains(.command) {
            // One record shows its transcript at that moment; several keep their answer and open the drawer.
            if case .thread(let ids) = route, ids.count > 1 {
                jump(to: id, at: citation.seconds)
            } else {
                open(video, at: citation.seconds)
            }
        } else {
            PlaybackRouter.shared.play(entryID: id, at: citation.seconds)
        }
    }

    /// The open session's ready videos, or else the latest ready one. Unlike `sessionSummaryIDs()` it does not
    /// mark the session as used, so the next nab still joins it.
    func currentSessionIDs() -> [String] {
        let ready = center.session.filter { $0.capture != nil }.map(\.id)
        if !ready.isEmpty { return ready }
        return center.entries.first { $0.capture != nil }.map { [$0.id] } ?? []
    }

    /// Opens the chat about `ids` and waits for a question or a press on Summarize.
    func ask(about ids: [String]) {
        guard !ids.isEmpty else { return }
        searchQuery = nil
        open(.thread(ids), focus: .answer)
    }

    /// The "Summarize" buttons: opens the chat and summarizes it unless that chat already started.
    func summarize(about ids: [String]) {
        guard !ids.isEmpty else { return }
        searchQuery = nil
        open(.thread(ids), focus: .answer)
        Task { await assistant.summarizeIfNew(ids) }
    }

    /// Copies the ready items among `ids` the way every copy in Nab works (`CaptureCenter.copy`): files for photos and
    /// clips, one context pack when anything is read as text, nothing but a note when a saved file is gone.
    func copy(_ ids: [String]) {
        center.copy(ids.compactMap { center.entry($0) })
    }

    /// Opens a video's page with its transcript scrolled to `seconds`.
    func open(_ entry: Entry, at seconds: TimeInterval) {
        searchQuery = nil
        open(.thread([entry.id]), focus: .transcript(at: seconds))
        jump(to: entry.id, at: seconds, page: true)
    }

    /// Opens a chat about the current video (or the open session when no page is open) and summarizes it
    /// unless that chat already started.
    func summarize() {
        let fromSession = currentIDs.isEmpty
        let ids = fromSession ? center.sessionSummaryIDs() : currentIDs
        guard !ids.isEmpty else { return }
        open(.thread(ids), focus: .answer)
        Task { await assistant.summarizeIfNew(ids) }
        if fromSession { center.consumeSession() }
    }

    /// ⌘J: ask AI about the current page; on its chat page the composer takes the keyboard.
    func askAboutPage() {
        if case .selection = route { return askAboutSelection() }
        let ids = currentIDs.isEmpty ? center.sessionSummaryIDs() : currentIDs
        guard !ids.isEmpty else { return }
        if case .thread(let current) = route, current == ids, showsChat {
            composerToken += 1
            return
        }
        searchQuery = nil
        open(.thread(ids), focus: .answer)
    }

    /// "Ask about N" on the selection page: the chat of the ready records among them, composer ready.
    func askAboutSelection() {
        guard case .selection(let ids) = route else { return }
        ask(about: ids.filter { center.entry($0)?.capture != nil })
    }

    /// ↩ on the sidebar: the page of the thread opens on its answer with the composer ready.
    func beginAsking() {
        guard case .thread(let ids) = route, !ids.isEmpty else { return askAboutPage() }
        if showsChat { composerToken += 1 } else { open(route, focus: .answer, composer: true) }
    }

    var pageCaptures: [Capture] {
        let ids = currentIDs.isEmpty ? center.sessionSummaryIDs() : currentIDs
        return ids.compactMap { center.entry($0)?.capture }
    }

    /// ⇧⌘C: copies the current page's items, or the open session when no page is open.
    func copyPage() {
        center.copySaying(
            (currentIDs.isEmpty ? center.sessionSummaryIDs() : currentIDs).compactMap { center.entry($0) })
    }

    /// The current chat as plain text, for pasting elsewhere.
    func copyChat() {
        guard let chat = assistant.conversation(currentIDs), !chat.messages.isEmpty else { return }
        Pasteboard.copy(
            chat.messages
                .map { ($0.role == .user ? "You" : "AI") + ": " + ($0.isSummaryRequest ? "Summarize" : $0.text) }
                .joined(separator: "\n\n"))
    }

    func export() { Exporter.save(pageCaptures) }

    func open(_ entry: Entry) {
        searchQuery = nil
        open(.thread([entry.id]))
    }

    // MARK: Sidebar

    /// The timeline as the sidebar lists it.
    func sections(filter: ThreadFilter? = nil) -> [DaySection] {
        ThreadList.rows(
            entries: center.entries, sessions: SessionGrouping.groups(center.entries), chats: assistant.conversations,
            filter: filter ?? self.filter, openSessionID: center.sessionID)
    }

    /// Every row on screen, top to bottom.
    var visibleRows: [ThreadRow] { ThreadNavigation.visible(sections(), flipped: flipped) }

    /// The items of the first thread of the list, nil while the library is empty.
    func firstThreadIDs() -> [String]? { sections(filter: .all).first?.rows.first?.entryIDs }

    /// Changes whenever an item comes or goes, so the window can look again at what it shows.
    var entriesStamp: Int {
        var hasher = Hasher()
        for entry in center.entries { hasher.combine(entry.id) }
        return hasher.finalize()
    }

    /// Keeps the right pane on something that exists: no thread chosen yet, or one whose items are gone, becomes the
    /// first thread of the list.
    func reconcile() {
        let ids: [String]
        switch route {
        case .thread(let list), .selection(let list): ids = list
        case .settings, .welcome: return
        }
        if !ids.isEmpty, ids.allSatisfy({ center.entry($0) != nil }) { return }
        guard let first = firstThreadIDs() else { return }
        replace(.thread(first))
    }

    /// The rows the list marks: what was picked in it, else the row of the open thread.
    func marked(in rows: [ThreadRow]) -> [String] {
        selection.ids.isEmpty ? ThreadSelection.marked(by: route, rows: rows) : selection.ids
    }

    /// A click on a row (⌘-click and ⇧-click pick several).
    func select(_ rowID: String, _ gesture: SelectionGesture = .replace) {
        let rows = visibleRows
        guard rows.contains(where: { $0.id == rowID }) else { return }
        if selection.ids.isEmpty {
            // A thread opened from elsewhere is the selection a ⌘-click or ⇧-click builds on.
            selection = ThreadSelection(ids: marked(in: rows), anchor: marked(in: rows).first)
        }
        selection.apply(gesture, to: rowID, order: rows.map(\.id))
        cursor = rowID
        commitSelection(rows)
    }

    private func commitSelection(_ rows: [ThreadRow]) {
        guard let next = selection.route(rows: rows) else { return }
        searchQuery = nil
        open(next, composer: false, keepSelection: true)
        let named = rows.filter { selection.ids.contains($0.id) }.map { $0.entryIDs.joined(separator: "+") }
        UIProbe.log("select rows=[\(named.joined(separator: ", "))]")
    }

    /// An arrow key: one row up or down; with ⇧ the selection grows to it.
    func move(by delta: Int, extend: Bool = false) {
        let rows = visibleRows
        let order = rows.map(\.id)
        let from = cursor ?? marked(in: rows).first
        guard let next = ThreadNavigation.step(from: from, by: delta, in: order) else { return }
        select(next, extend ? .extend : .replace)
    }

    /// → opens the session under the cursor, ← closes it.
    func expand(_ open: Bool) {
        let rows = visibleRows
        guard let id = cursor ?? marked(in: rows).first, let row = rows.first(where: { $0.id == id }),
            case .session = row.kind, ThreadNavigation.isExpanded(row, flipped: flipped) != open
        else { return }
        flip(row)
    }

    /// Opens or closes a session row.
    func flip(_ row: ThreadRow) {
        if flipped.contains(row.id) { flipped.remove(row.id) } else { flipped.insert(row.id) }
    }

    #if DEBUG
        /// `lib:select:<id>`: the row with that id, or the one whose only item that is; else the thread of that item.
        func simulateSelect(_ id: String) {
            let rows = visibleRows
            if let row = rows.first(where: { $0.id == id || $0.entryIDs == [id] }) {
                select(row.id)
            } else {
                open(.thread([id]), composer: false)
            }
        }

        /// `lib:multi:<id>,<id>`: the first row, then the others added as ⌘-clicks do.
        func simulateMulti(_ ids: [String]) {
            let rows = visibleRows
            let picked = ids.compactMap { id in rows.first { $0.id == id || $0.entryIDs == [id] }?.id }
            guard let first = picked.first else { return UIProbe.log("hook unknown=lib:multi:\(ids)") }
            select(first)
            for id in picked.dropFirst() { select(id, .toggle) }
        }
    #endif

    // MARK: Removing

    func remove(_ entry: Entry) { remove(entries: [entry.id], rows: []) }

    /// The rows an action on `row` covers: the whole selection when `row` is part of it, else just the row.
    func targets(for row: ThreadRow) -> [ThreadRow] {
        let rows = visibleRows
        let picked = marked(in: rows)
        guard picked.count > 1, picked.contains(row.id) else { return [row] }
        return rows.filter { picked.contains($0.id) }
    }

    /// ⌘⌫ and Remove from Library: the selected rows' items leave the library and the neighbor row opens. Nothing
    /// asks: the toast offers Undo for a few seconds.
    func remove(rows: [ThreadRow]) {
        var seen: Set<String> = []
        remove(entries: rows.flatMap(\.entryIDs).filter { seen.insert($0).inserted }, rows: rows)
    }

    private func remove(entries ids: [String], rows: [ThreadRow]) {
        guard !ids.isEmpty else { return }
        let visible = visibleRows
        let gone = Set(rows.flatMap { [$0.id] + $0.children.map(\.id) })
        let next = ThreadNavigation.neighbor(afterRemoving: gone, in: visible.map(\.id))
            .flatMap { id in visible.first { $0.id == id } }
        let removed = Set(ids)
        center.remove(removed)
        backStack.removeAll { Self.refers(to: removed, $0) }
        forwardStack.removeAll { Self.refers(to: removed, $0) }
        if let next {
            let keep = next.entryIDs.filter { !removed.contains($0) }
            if !keep.isEmpty { return replace(.thread(keep)) }
        }
        if case .thread(let current) = route, current.contains(where: removed.contains) { route = .thread([]) }
        reconcile()
    }

    private static func refers(to removed: Set<String>, _ route: Route) -> Bool {
        switch route {
        case .thread(let ids), .selection(let ids): ids.contains(where: removed.contains)
        case .settings, .welcome: false
        }
    }

    // MARK: Library menu

    func canPerform(_ command: LibraryCommand) -> Bool {
        switch command {
        case .ask, .copyContext: !currentIDs.isEmpty || !center.session.isEmpty
        case .showTranscript, .find: !currentIDs.isEmpty
        case .remove: !currentIDs.isEmpty && searchQuery == nil
        case .back: !backStack.isEmpty
        case .forward: !forwardStack.isEmpty
        case .toggleSidebar, .search: true
        }
    }

    func perform(_ command: LibraryCommand) {
        switch command {
        case .ask: askAboutPage()
        case .copyContext: copyPage()
        case .showTranscript: transcriptRequest += 1
        case .find: findRequest += 1
        case .remove: removeMarked()
        case .back: goBack()
        case .forward: goForward()
        case .toggleSidebar: sidebarWanted.toggle()
        case .search: searchQuery = ""
        }
    }

    /// Removes the rows that are picked, else the row of the open thread.
    func removeMarked() {
        let rows = visibleRows
        let ids = Set(marked(in: rows))
        let picked = rows.filter { ids.contains($0.id) }
        if !picked.isEmpty { return remove(rows: picked) }
        remove(entries: currentIDs, rows: [])
    }
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var empty: Bool { model.center.entries.isEmpty }

    private var sidebarShown: Bool {
        !empty && model.route != .welcome
            && LibraryLayout.sidebarShown(
                wanted: model.sidebarWanted, width: model.windowWidth, drawerOpen: model.drawerOpen)
    }

    var body: some View {
        ZStack {
            shell
                .padding(Space.s)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Scoped, so opening a result from the palette does not animate the page it opens.
                .animation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion)) {
                    $0.blur(radius: model.searchQuery == nil ? 0 : 2)
                }
            if model.searchQuery != nil {
                SearchPalette(model: model)
                    .transition(.opacity.animation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion)))
            }
            LibraryToastLayer(center: model.center)
        }
        .libraryGround()
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            model.windowWidth = Double($0)
        }
        .onChange(of: model.entriesStamp, initial: true) { model.reconcile() }
        .onChange(of: sidebarShown, initial: true) { UIProbe.state("sidebar", " shown=\(sidebarShown)") }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // The toolbar carries no title: the sidebar and the page say where you are.
        .toolbar(removing: .title)
        .toolbar { toolbar }
    }

    /// The sidebar beside the page of the chosen thread; the whole window is the empty-library view, the welcome, or
    /// (while the library has nothing) Settings.
    @ViewBuilder private var shell: some View {
        if model.route == .welcome {
            OnboardingView(model: model).transition(.page)
        } else if empty, model.route != .settings {
            EmptyLibraryPage(model: model)
        } else {
            HStack(spacing: Space.s) {
                if sidebarShown { LibrarySidebar(model: model).transition(.opacity) }
                LibraryDetail(model: model)
            }
            .animation(Motion.resolved(Motion.settle, reduceMotion: reduceMotion), value: sidebarShown)
        }
    }

    /// The same items on every page, each a fixed width, so nothing in the toolbar moves while you browse.
    /// Actions that belong to one page live on that page. The shortcuts live in the Library menu.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Sidebar", systemImage: "sidebar.left") { model.perform(.toggleSidebar) }
                .disabled(empty)
                .help("Show or hide the sidebar (⌃⌘S)")
            Button("Back", systemImage: "chevron.left", action: model.goBack)
                .disabled(model.backStack.isEmpty)
                .help("Back (⌘[)")
            Button("Forward", systemImage: "chevron.right", action: model.goForward)
                .disabled(model.forwardStack.isEmpty)
                .help("Forward (⌘])")
        }
        ToolbarItem(placement: .principal) {
            SearchTerm { model.searchQuery = "" }
                .libraryCell()
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) {
            NabButton("Nab a link", shortcut: "⇧⌘V", action: model.center.pasteLinks)
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .help("Add every link on the clipboard (⇧⌘V)")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) {
            Button("Settings", systemImage: "gearshape") { model.go(.settings) }
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings (⌘,)")
        }
    }
}

/// The context menu of a video, wherever it is listed.
struct EntryContextMenu: ViewModifier {
    let entry: Entry
    let model: LibraryModel

    func body(content: Content) -> some View {
        content.contextMenu {
            Button(entry.phase == .failed ? "Try Again" : "Fetch Again") { model.center.retry(entry.id) }
            Button("Open on \(entry.source.displayName)") {
                // Only a record the player can play has a tab to bring forward; any other opens its page.
                if PlaybackRouter.canPlay(entryID: entry.id) {
                    PlaybackRouter.shared.openInBrowser(entryID: entry.id)
                } else {
                    NSWorkspace.shared.open(entry.url)
                }
            }
            Button("Copy Link") { Pasteboard.copy(entry.url.absoluteString) }
            Divider()
            Button("Remove from Library", role: .destructive) { model.remove(entry) }
        }
    }
}

extension View {
    func entryContextMenu(_ entry: Entry, model: LibraryModel) -> some View {
        modifier(EntryContextMenu(entry: entry, model: model))
    }
}
