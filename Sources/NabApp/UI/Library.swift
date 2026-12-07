import AppKit
import NabCore
import SwiftUI

/// The library window. Nab is a menu bar app; while this window is open it also takes a Dock icon
/// and a place in ⌘Tab, and gives them back when the window closes.
@MainActor
final class LibraryWindowController: NSObject, NSWindowDelegate {
    static let windowID = NSUserInterfaceItemIdentifier("NabLibrary")
    /// The window has one size: every page is laid out for it, so nothing reflows, crops or leaves a gap.
    static let size = NSSize(width: 1240, height: 800)
    private let window: NSWindow
    private let model: LibraryModel

    init(center: CaptureCenter, assistant: Assistant) {
        model = LibraryModel(center: center, assistant: assistant)
        let host = NSHostingController(rootView: LibraryView(model: model))
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = []
        window = NSWindow(contentViewController: host)
        super.init()
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.collectionBehavior.insert(.fullScreenNone)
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
        // Only the position is remembered; a frame saved while the window could be resized keeps its top-left corner.
        let restored = window.setFrameUsingName("NabLibrary")
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        let screen = window.screen ?? NSScreen.main
        window.setContentSize(
            NSSize(width: Self.size.width, height: min(Self.size.height, screen?.visibleFrame.height ?? .infinity)))
        if restored {
            window.setFrameTopLeftPoint(topLeft)
            window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
        } else {
            window.center()
        }
    }

    /// Brings the window forward. One id opens that video, several (or `chat`) open a session page.
    /// The window is on screen with the chat's page.
    func shows(chat: String) -> Bool { window.isVisible && model.shownChat == chat }

    func show(select ids: [String], chat: Bool = false) {
        if chat || ids.count > 1 {
            if !ids.isEmpty { model.go(.session(ids)) }
        } else if let id = ids.first {
            model.go(.video(id))
        }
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

    /// Opens the chat page of the capture session that is open now, or the home page when there is none.
    func showCurrentSession() {
        let ids = model.currentSessionIDs()
        model.go(ids.isEmpty ? .home : .session(ids))
        bringForward()
    }

    func showSearch(query: String) {
        model.searchQuery = query
        bringForward()
    }

    #if DEBUG
        /// `NAB_OPEN`'s `lib:<name>` steps: `jump:<seconds>` scrolls the open video's transcript to that moment.
        func simulate(_ name: String) {
            if name.hasPrefix("palette:") {
                // The ⌘K palette's keys without a keyboard: `palette:select:<n>`, `palette:showall:<group>`,
                // `palette:return`, `palette:cmdreturn`.
                NotificationCenter.default.post(
                    name: SearchPalette.probeNotice, object: String(name.dropFirst("palette:".count)))
            } else if name.hasPrefix("jump:"), let seconds = Double(name.dropFirst("jump:".count)),
                case .video(let id) = model.route
            {
                model.jump(to: id, at: seconds)
            } else {
                UIProbe.log("hook unknown=lib:\(name)")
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

    func windowWillClose(_ notification: Notification) {
        DockPresence.update(closing: window)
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

@MainActor
@Observable
final class LibraryModel {
    let center: CaptureCenter
    let assistant: Assistant

    enum Route: Hashable {
        case home
        case session([String])
        case video(String)
        case settings
        case welcome
    }

    private(set) var route = Route.home {
        // A page that shows a chat shows its answer: it is seen (T2.2).
        didSet { if let chat = shownChat { assistant.markSeen(chat) } }
    }
    /// The welcome's current step, kept here so a trip to Settings and back lands on the same step.
    var welcomeStep = 0
    private(set) var backStack: [Route] = []
    private(set) var forwardStack: [Route] = []
    /// The ⌘K palette's text; nil while the palette is closed.
    var searchQuery: String?

    /// A transcript moment to scroll to; `token` makes a repeated click scroll again.
    struct Focus: Equatable {
        let entryID: String
        let seconds: TimeInterval
        let token = UUID()
    }
    var focus: Focus?
    /// Opens the floating AI window on these videos; set by the app delegate.
    @ObservationIgnored var askInWindow: (([String]) -> Void)?

    init(center: CaptureCenter, assistant: Assistant) {
        self.center = center
        self.assistant = assistant
    }

    func go(_ route: Route) {
        guard route != self.route else { return }
        backStack.append(self.route)
        forwardStack.removeAll()
        self.route = route
        // A page reads `focus` when it appears, so a moment from an earlier visit must not scroll the next one.
        focus = nil
        UIProbe.log("route=\(route)")
    }

    /// The chat the current page shows, if it shows one.
    var shownChat: String? {
        switch route {
        case .session(let ids): Conversation.id(for: ids)
        case .video(let id): Conversation.id(for: [id])
        default: nil
        }
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(route)
        route = previous
        UIProbe.log("route=\(route)")
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(route)
        route = next
        UIProbe.log("route=\(route)")
    }

    /// The videos the current page is about.
    var currentIDs: [String] {
        switch route {
        case .session(let ids): ids
        case .video(let id): [id]
        case .home, .settings, .welcome: []
        }
    }

    func jump(to entryID: String, at seconds: TimeInterval) { focus = Focus(entryID: entryID, seconds: seconds) }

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
            switch route {
            case .session, .video: jump(to: id, at: citation.seconds)
            case .home, .settings, .welcome: open(video, at: citation.seconds)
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
        go(.session(ids))
    }

    /// The "Summarize" buttons: opens the chat and summarizes it unless that chat already started.
    func summarize(about ids: [String]) {
        guard !ids.isEmpty else { return }
        searchQuery = nil
        go(.session(ids))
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
        go(.video(entry.id))
        jump(to: entry.id, at: seconds)
    }

    /// Opens a chat about the current video (or the open session from the home page) and summarizes it
    /// unless that chat already started.
    func summarize() {
        let fromSession = currentIDs.isEmpty
        let ids = fromSession ? center.sessionSummaryIDs() : currentIDs
        guard !ids.isEmpty else { return }
        go(.session(ids))
        Task { await assistant.summarizeIfNew(ids) }
        if fromSession { center.consumeSession() }
    }

    /// ⌘J: ask AI about the current page.
    func askAboutPage() {
        if case .session = route { return }
        let ids = currentIDs.isEmpty ? center.sessionSummaryIDs() : currentIDs
        guard !ids.isEmpty else { return }
        go(.session(ids))
    }

    var pageCaptures: [Capture] {
        let ids = currentIDs.isEmpty ? center.sessionSummaryIDs() : currentIDs
        return ids.compactMap { center.entry($0)?.capture }
    }

    /// ⇧⌘C: copies the current page's items, or the open session from the home page.
    func copyPage() {
        copy(currentIDs.isEmpty ? center.sessionSummaryIDs() : currentIDs)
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

    func remove(_ entry: Entry) {
        center.remove([entry.id])
        if route == .video(entry.id) { go(.home) }
    }

    func open(_ entry: Entry) {
        searchQuery = nil
        go(.video(entry.id))
    }

    /// Title of the current page for the breadcrumb.
    var pageTitle: String {
        switch route {
        case .home: "Library"
        case .session(let ids):
            Set(ids) == Set(center.session.filter { $0.capture != nil }.map(\.id)) ? "This session" : "Chat"
        case .video(let id): center.entry(id)?.title ?? "Item"
        case .settings: "Settings"
        case .welcome: "Welcome"
        }
    }
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            page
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
        }
        .libraryGround()
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // The breadcrumb names the page; without this the window title "Nab" sits next to it on inner pages.
        .toolbar(removing: .title)
        .toolbar { toolbar }
        .background { hiddenShortcuts }
    }

    /// One page at a time. The old page leaves at once and the new one fades in over the ground, so two
    /// layouts never blend into each other.
    @ViewBuilder private var page: some View {
        switch model.route {
        case .home:
            HomePage(model: model).transition(.page)
        case .session(let ids):
            SessionPage(ids: ids, model: model).id(Conversation.id(for: ids)).transition(.page)
        case .video(let id):
            VideoPage(entryID: id, model: model).id(id).transition(.page)
        case .settings:
            SettingsView(
                assistant: model.assistant, shortcutAvailable: model.center.shortcutAvailable
            )
            .transition(.page)
        case .welcome:
            OnboardingView(model: model).transition(.page)
        }
    }

    /// The same items on every page, each a fixed width, so nothing in the toolbar moves while you browse.
    /// Actions that belong to one page live on that page.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.left", action: model.goBack)
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model.backStack.isEmpty)
                .help("Back (⌘[)")
            Button("Forward", systemImage: "chevron.right", action: model.goForward)
                .keyboardShortcut("]", modifiers: .command)
                .disabled(model.forwardStack.isEmpty)
                .help("Forward (⌘])")
        }
        ToolbarItem(placement: .navigation) {
            Breadcrumb(model: model)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .principal) {
            SearchTerm { model.searchQuery = "" }
                .libraryCell()
                .keyboardShortcut("k", modifiers: .command)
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

    /// Shortcuts whose button is not on screen for the current page.
    @ViewBuilder private var hiddenShortcuts: some View {
        ZStack {
            Button("Ask AI", action: model.askAboutPage).keyboardShortcut("j", modifiers: .command)
            if model.route != .home {
                Button("Copy", action: model.copyPage).keyboardShortcut("c", modifiers: [.command, .shift])
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Library › This session › Learn Python
private struct Breadcrumb: View {
    let model: LibraryModel

    var body: some View {
        HStack(spacing: Space.xs) {
            if model.route == .home {
                Text("Library").font(Typeface.rowTitle).foregroundStyle(Palette.ink)
            } else {
                crumb("Library") { model.go(.home) }
                chevron
                if case .video(let id) = model.route, inSession(id) {
                    crumb("This session") { model.go(.session(model.currentSessionIDs())) }
                    chevron
                }
                Text(model.pageTitle)
                    .font(Typeface.rowTitle)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, Space.s)
        // A fixed width keeps the search field and the buttons where they are on every page.
        .frame(width: 300, height: 32, alignment: .leading)
        .libraryCell()
        .accessibilityElement(children: .contain)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(Typeface.iconMicro).foregroundStyle(Palette.inkTertiary)
    }

    private func crumb(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Typeface.meta)
            .foregroundStyle(Palette.inkTertiary)
            .help("Go to \(title)")
    }

    private func inSession(_ id: String) -> Bool { model.center.session.contains { $0.id == id && $0.capture != nil } }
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
