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
    /// The pin (⌘P): an outside click does not take the window away. Resets when the window closes.
    var isPinned = false
    /// The window is on screen (not hidden, not stepped aside): announcements are only for what is in front.
    var onScreen = false
    /// The visible height of the screen the window is on; the answer area's ceiling follows it.
    var visibleHeight: CGFloat = 800
    /// A line that takes the key hints' place for a moment ("Copied", "Wait for the answer…").
    var notice: String?
    @ObservationIgnored private var noticeToken = 0
    /// A scripted or keyed request to move the reading position to an edge; the view acts on a new token.
    var scrollRequest: (token: Int, edge: Edge)?

    func say(_ text: String, for seconds: Double) {
        noticeToken += 1
        let token = noticeToken
        notice = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.noticeToken == token { self?.notice = nil }
        }
    }

    @ObservationIgnored var cite: (Citation) -> Void = { _ in }
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var ensureSummary: () -> Void = {}
    @ObservationIgnored var later: () -> Void = {}
    @ObservationIgnored var summarize: () -> Void = {}
    @ObservationIgnored var sent: (AskScope, Bool, Int) -> Void = { _, _, _ in }
    @ObservationIgnored var setHeight: (CGFloat) -> Void = { _ in }
    #if DEBUG
        /// Where the answer area is in the window's content (top-left origin), for the `ask:textdown` hook.
        @ObservationIgnored var answerFrame: CGRect = .zero
    #endif
    @ObservationIgnored var togglePin: () -> Void = {}
    @ObservationIgnored var stop: () -> Void = {}
    @ObservationIgnored var openRecent: (String) -> Void = { _ in }

    var latest: String? { focusID ?? latestID }
    var ids: [String] {
        AskScope.windowIDs(locked: locked, pinned: pinned, scope: scope, session: sessionIDs, latest: latest)
    }
    var showsPicker: Bool { pinned == nil && AskScope.offersChoice(session: sessionIDs, latest: latest) }
}

enum AskMetrics {
    static let width: CGFloat = 700
    static let topOffset: CGFloat = 80
    /// The gap between the ring and everything inside it.
    static let ringGap = Space.s
    /// One left and right edge for the record chip, the strip's text, the answer, the composer's text and the pin and
    /// send buttons: this far from the ring (T8.7). Rows draw their own box `ringGap` in, so their content sits
    /// `inset` inside the box.
    static let edge = Space.l
    static let inset = edge - ringGap
    /// What the "+N" badge of a one-line chip row takes.
    static let chipBadgeWidth: CGFloat = 40
    static let chipSpacing: CGFloat = 6
    /// The composer grows to this many lines, then scrolls.
    static let composerLines = 6
    /// How long "Copied" and the busy reminder stay in the hints' place.
    static let copiedNotice: Double = 1.5
    static let busyNotice: Double = 2
}

/// A glass panel near the top centre of the screen to ask about the open session or the latest video without
/// opening the library. Streaming and saving stay in `Assistant`, so closing the window never stops an answer.
@MainActor
final class AskWindowController {
    private let panel: FloatingPanel
    private let model = AskModel()
    /// Where the window is: open or gone. Every move goes through `AskPresence.next`.
    private(set) var presence = AskPresence.hidden
    private let center: CaptureCenter
    private let assistant: Assistant
    private let openLibrary: ([String]) -> Void
    private let openVideo: (String, TimeInterval) -> Void
    /// The menu bar icon's rect on screen, for the close that drops toward it (T8.8).
    private let iconAnchor: () -> NSRect?
    private let capsule = WritingCapsule()
    private var monitors: [Any] = []
    /// Another application coming to the front (T8.4); installed with the monitors.
    private var appObserver: NSObjectProtocol?
    /// A height that came while a mouse button was down, set on the release.
    private var heldHeight: CGFloat?
    private var releaseTimer: Timer?
    /// When a timecode was last followed; the clicks that its consequences cause elsewhere do not close the window.
    private var lastCitation: Date?

    /// A window on its way out counts as closed, so a click or shortcut during the animation opens it again.
    var isVisible: Bool { panel.isVisible && !panel.isClosing }

    init(
        center: CaptureCenter, assistant: Assistant, openLibrary: @escaping ([String]) -> Void,
        openVideo: @escaping (String, TimeInterval) -> Void, iconAnchor: @escaping () -> NSRect? = { nil }
    ) {
        self.iconAnchor = iconAnchor
        self.center = center
        self.assistant = assistant
        self.openLibrary = openLibrary
        self.openVideo = openVideo
        let model = model
        panel = FloatingPanel(size: NSSize(width: AskMetrics.width, height: 360), cornerRadius: Radius.ring) {
            AskView(model: model, assistant: assistant, center: center)
        }
        panel.title = "Ask Nab"
        panel.setAccessibilityLabel("Ask Nab")
        panel.isMovable = true
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelMoved() }
        }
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
        model.setHeight = { [weak self] in self?.resize(to: $0) }
        model.togglePin = { [weak self] in self?.togglePin() }
        model.stop = { [weak self] in self?.stopAnswer() }
        model.openRecent = { [weak self] in self?.openChat($0) }
    }

    /// Opens the window. `ids` come from a caller that already knows what to ask about; without them it opens on
    /// the session, or on the latest video when the session is empty. A link can come from any web page, so with
    /// `holdsSummary` (and with a `draft`, which only fills the field) nothing is sent until the user asks. A `focus`
    /// is the record the shortcut nabbed from the front tab: the scope starts on it whatever the session holds.
    func show(ids: [String]? = nil, focus: String? = nil, draft: String? = nil, holdsSummary: Bool = false) {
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
        if !panel.isVisible { placeWindow() }
        presentWindow()
    }

    /// The close command (⌘W, the close button, "Later", a trip to Settings or the library): the window goes,
    /// whatever is being written; the answer keeps coming.
    func close() {
        if presence == .window { handle(.closeCommand) }
    }

    /// Every way the window moves: the event and what the window knows go through the table.
    func handle(_ event: AskEvent) {
        let context = AskContext(
            pinned: model.isPinned, sinceCitation: lastCitation.map { Date.now.timeIntervalSince($0) })
        let next = AskPresence.next(presence, event, context)
        UIProbe.log("ask event=\(event) pinned=\(model.isPinned) next=\(next)")
        guard next != presence else { return }
        switch next {
        case .hidden:
            let anchor = menuBarAnchor()
            let style = AskCloseStyle.choose(
                event: event, writing: assistant.isStreaming(model.ids), reduceMotion: LightMotion.reduceMotion,
                iconKnown: anchor != nil)
            UIProbe.log("ask close style=\(style)")
            hideWindow(style: style, anchor: anchor)
        case .window: presentWindow()
        }
    }

    /// The window is on screen on this chat.
    func shows(chat: String) -> Bool { presence == .window && Conversation.id(for: model.ids) == chat }

    private func presentWindow() {
        capsule.hide()
        model.onScreen = true
        panel.present(probe: "ask.open")
        panel.makeKey()
        UIProbe.log("ax title=\(panel.accessibilityTitle() ?? panel.title)")
        model.focusRequest += 1
        install()
        become(.window, chat: model.ids)
        assistant.markSeen(Conversation.id(for: model.ids))
    }

    /// The icon's rect when it really is in the menu bar of a screen (not before it is laid out, not hidden).
    private func menuBarAnchor() -> NSRect? {
        guard let anchor = iconAnchor(),
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }),
            anchor.minY >= screen.visibleFrame.maxY - 1
        else { return nil }
        return anchor
    }

    private func hideWindow(style: AskCloseStyle, anchor: NSRect?) {
        removeMonitors()
        model.choosing = false
        model.onScreen = false
        switch style {
        case .plain: panel.dismiss(probe: "ask.close")
        case .fade: panel.dismissFading()
        case .drop:
            if let anchor {
                panel.dismissToward(anchor) { [capsule] in capsule.show(under: anchor) }
            } else {
                panel.dismissFading()
            }
        }
        become(.hidden, chat: model.ids)
    }

    private func become(_ next: AskPresence, chat ids: [String]) {
        let changed = next != presence
        presence = next
        guard changed else { return }
        // The pin lasts as long as the window does (T2.5).
        if next == .hidden { model.isPinned = false }
        let name =
            switch next {
            case .hidden: "hidden"
            case .window: "window"
            }
        UIProbe.log("ask presence=\(name) chat=\(Conversation.id(for: ids)) draft=\(model.draft.count)")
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
            case "appswitch": handle(.appSwitch)
            case "summarize": summarizeNow()
            case "strip":
                let rows = AskLayout.strip(
                    writing: assistant.writing, unseen: assistant.unseenChats,
                    current: Conversation.id(for: model.ids)
                ).rows
                if let number = Int(text), rows.indices.contains(number - 1) { openChat(rows[number - 1].chat) }
            case "pin": togglePin()
            case "textdown": pressAnswerText(at: Double(text) ?? 0.5)
            case "stop": stopAnswer()
            case "recent":
                let rows = AskLayout.recent(assistant.previews(entries: center.entries))
                if let number = Int(text), rows.indices.contains(number - 1) { openChat(rows[number - 1].id) }
            case "scroll":
                model.scrollRequest = ((model.scrollRequest?.token ?? 0) + 1, text == "top" ? .top : .bottom)
            case "move":
                let delta = text.split(separator: ",").compactMap { Double($0) }
                if delta.count == 2 {
                    panel.setFrameOrigin(NSPoint(x: panel.frame.minX + delta[0], y: panel.frame.minY + delta[1]))
                }
            case "draft": model.draft = text
            case "send":
                model.draft = text
                send()
            default: UIProbe.log("hook unknown=ask:\(name)")
            }
        }

        /// `ask:textdown[:<share>]`: a press on the answer text, `share` of the way down the answer area (half by
        /// default), released 400 ms later, posted into the app's own event queue (no Accessibility permission). The
        /// release is fired from the run loop's common modes so it also runs inside the text's selection tracking.
        private func pressAnswerText(at share: Double) {
            let frame = model.answerFrame
            guard let host = panel.contentView, frame.width > 0, frame.height > 0 else {
                return UIProbe.log("hook refused=ask:textdown reason=no answer")
            }
            let point = host.convert(NSPoint(x: frame.minX + 60, y: frame.minY + frame.height * share), to: nil)
            let window = panel.windowNumber
            UIProbe.log("ask textdown x=\(Int(point.x)) y=\(Int(point.y))")
            Self.postMouse(.leftMouseDown, at: point, window: window)
            let release = Timer(timeInterval: 0.4, repeats: false) { _ in
                MainActor.assumeIsolated {
                    Self.postMouse(.leftMouseUp, at: point, window: window)
                    UIProbe.log("ask textup")
                }
            }
            RunLoop.main.add(release, forMode: .common)
        }

        private static func postMouse(_ type: NSEvent.EventType, at point: NSPoint, window: Int) {
            guard
                let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return }
            NSApp.postEvent(event, atStart: false)
        }
    #endif

    /// A click outside closes the window, unless the click is what following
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
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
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

    /// ⌘C copies the last message on screen, a failed or stopped one too, and says so.
    private func copyAnswer() {
        guard
            let message = assistant.conversation(model.ids)?.messages.last(where: {
                $0.role == .assistant && !$0.text.isEmpty
            })
        else { return }
        Pasteboard.copy(message.text)
        model.say("Copied", for: AskMetrics.copiedNotice)
    }

    private func openInLibrary() {
        let ids = model.ids
        close()
        if !ids.isEmpty { openLibrary(ids) }
    }

    // MARK: Pin, place and chats

    /// ⌘P and the pin button: while pinned, an outside click leaves the window alone.
    private func togglePin() {
        model.isPinned.toggle()
        UIProbe.log("ask pin=\(model.isPinned ? "on" : "off")")
    }

    /// ⌘. and Stop: ends the answer; a question still held comes back into the field.
    private func stopAnswer() {
        let ids = model.ids
        guard assistant.isStreaming(ids) || assistant.isWaiting(ids) else { return }
        let returned = assistant.stop(ids)
        if let returned { model.draft = model.draft.isEmpty ? returned : returned + "\n" + model.draft }
        UIProbe.log("ask stop returned=\(returned != nil) draft=\(model.draft.count)")
    }

    /// A chat picked from `Recent`: the window pins its records and stays quiet (no summary starts by itself).
    private func openChat(_ chat: String) {
        guard let ids = assistant.entryIDs(ofChat: chat), !ids.isEmpty else { return }
        model.choosing = false
        model.pinned = ids
        model.holdsSummary = true
        model.lockState.reset()
        model.focusRequest += 1
        assistant.markSeen(chat)
        UIProbe.log("ask recent chat=\(chat) records=\(ids.count)")
    }

    private static func screenKey(_ screen: NSScreen?) -> UInt32 {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// The screen of the front application's front window (display coordinates from the window list: only owner,
    /// layer and bounds are read, which needs no permission); nil when Nab itself is in front or nothing matches.
    private func frontAppScreen() -> NSScreen? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            pid != ProcessInfo.processInfo.processIdentifier,
            let primary = NSScreen.screens.first?.frame.height,
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        let frames = NSScreen.screens.map(\.frame)
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                bounds.width > 100, bounds.height > 100,
                let index = AskLayout.screenIndex(ofWindow: bounds, screens: frames, primaryHeight: primary)
            else { continue }
            return NSScreen.screens[index]
        }
        return nil
    }

    /// Puts the window where it opens: on the screen of the application in front (the cursor's screen when that is
    /// not known), at the top centre. Nothing is remembered: a drag holds only until the window closes (T8.5).
    private func placeWindow() {
        let mouse = NSEvent.mouseLocation
        let front = frontAppScreen()
        let screen =
            front ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? .zero
        let key = Self.screenKey(screen)
        let corner = AskLayout.defaultTopLeft(size: panel.frame.size, visible: visible, topOffset: AskMetrics.topOffset)
        panel.setFrameTopLeftPoint(corner)
        model.visibleHeight = visible.height
        UIProbe.log(
            "ask place screen=\(key) source=\(front == nil ? "cursor" : "front-app") x=\(Int(corner.x)) top=\(Int(corner.y))"
        )
    }

    /// The content got taller or shorter: the panel follows.
    /// While a mouse button is down the height waits and is set once on the release (`AskLayout.heightStep`).
    private func resize(to height: CGFloat) {
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        switch AskLayout.heightStep(content: height, current: panel.frame.height, pressed: pressed) {
        case .keep: return
        case .hold(let next):
            heldHeight = next
            waitForRelease()
        case .apply(let next):
            heldHeight = nil
            UIProbe.log("ask window height=\(Int(next))")
            panel.setHeight(next)
        }
    }

    /// Polls for the release from the run loop's common modes, so it also runs during a selection's mouse tracking.
    private func waitForRelease() {
        guard releaseTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.releaseTimer?.invalidate()
                self.releaseTimer = nil
                if let held = self.heldHeight { self.resize(to: held) }
            }
        }
        releaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The window was dragged (by its header): the visible height follows the screen it is on now. The place is not kept.
    private func panelMoved() {
        guard panel.isVisible, !panel.isClosing, let visible = panel.screen?.visibleFrame else { return }
        model.visibleHeight = visible.height
    }

    // MARK: Events

    private func install() {
        removeMonitors()
        if !UIProbe.ignoresOutsideClicks { installClickMonitors() }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isNab = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            MainActor.assumeIsolated { if !isNab { self?.handle(.appSwitch) } }
        }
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
        // Text being composed (an input method, the accent menu) is the field's: esc, Tab and ⌘↩ go to it.
        let composing = (panel.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        if flags.isEmpty {
            switch key {
            case kVK_Escape:
                if composing { return false }
                handle(.escape)
                return true
            case kVK_Tab:
                // Tab switches the scope only while the picker shows; otherwise it moves through the controls.
                guard model.showsPicker, !composing else { return false }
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
        case (kVK_ANSI_P, false):
            togglePin()
            return true
        case (kVK_ANSI_1, false), (kVK_ANSI_2, false):
            let rows = AskLayout.strip(
                writing: assistant.writing, unseen: assistant.unseenChats, current: Conversation.id(for: model.ids)
            ).rows
            let index = key == kVK_ANSI_1 ? 0 : 1
            guard rows.indices.contains(index) else { return false }
            openChat(rows[index].chat)
            return true
        case (kVK_ANSI_Period, false):
            stopAnswer()
            return true
        case (kVK_Return, false), (kVK_ANSI_KeypadEnter, false):
            return composing ? false : summarizeNow()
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
    /// The height the answer's content wants, and the tallest the area has been while an answer is written.
    @State private var contentHeight: CGFloat = 120
    @State private var grown: CGFloat = 0
    @State private var position = ScrollPosition()
    /// Whether the reader was at the bottom the last time they stopped scrolling.
    @State private var followsBottom = true
    @State private var atBottom = true
    @State private var scrollLog = 0

    /// What moves the reading position: a new opening, another chat, a new question.
    private struct ScrollKey: Equatable {
        var chat: String
        var open: Int
        var question: UUID?
    }

    private struct ScrollMetrics: Equatable {
        var offset: CGFloat
        var content: CGFloat
        var viewport: CGFloat
        var atBottom: Bool { offset + viewport >= content - 24 }
    }

    var body: some View {
        let ids = model.ids
        let messages = assistant.conversation(ids)?.messages ?? []
        let streaming = assistant.isStreaming(ids)
        let busy = streaming || assistant.isWaiting(ids)
        VStack(spacing: 8) {
            header(ids)
            strip(current: Conversation.id(for: ids))
            hairline
            answerCell(ids, messages: messages, streaming: streaming, busy: busy)
            hairline
            composer(ids, busy: busy)
            hints(
                chatIsEmpty: messages.isEmpty, scopePickerVisible: model.showsPicker, busy: busy,
                hasRecords: !ids.isEmpty, hasAnswer: messages.contains { $0.role == .assistant && !$0.failed })
        }
        .padding(AskMetrics.ringGap)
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
        .onChange(of: busy) { _, now in announce(busy: now, ids: ids) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask Nab")
    }

    private func cite(_ url: URL) -> OpenURLAction.Result {
        guard let citation = Citation(url: url) else { return AnswerLinks.handle(url) }
        model.cite(citation)
        return .handled
    }

    /// VoiceOver hears that an answer started, and how it ended; only while the window is in front.
    private func announce(busy: Bool, ids: [String]) {
        guard model.onScreen else { return }
        var text = "Answering"
        if !busy {
            guard let last = assistant.conversation(ids)?.messages.last(where: { $0.role == .assistant }) else {
                return
            }
            text = last.failed ? last.text : last.stopped == true ? "Stopped" : "Answer ready"
        }
        AccessibilityNotification.Announcement(text).post()
        UIProbe.log("ask announce=\(text)")
    }

    private var hairline: some View {
        Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 10)
    }

    // MARK: Header

    /// The other side of the picker names the record itself, so it reads right for a photo as for a video.
    private var latestTitle: String {
        model.latest.flatMap { center.entry($0)?.title }.map(AskScope.shortTitle) ?? "Latest"
    }

    @ViewBuilder private var scopePicker: some View {
        if model.showsPicker {
            SegmentedPicker(
                [
                    (value: AskScope.session, title: "Session · \(model.sessionIDs.count)"),
                    (value: AskScope.latest, title: latestTitle),
                ], selection: $model.scope)
            Keycap("⇥")
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            RecentMenu(assistant: assistant, center: center, pick: model.openRecent)
            ModelMenu(assistant: assistant)
            EffortMenu(assistant: assistant)
            PinButton(on: model.isPinned, action: model.togglePin)
        }
    }

    private func header(_ ids: [String]) -> some View {
        let videos = ids.compactMap { center.entry($0) }
        let rows = AskLayout.headerRows(records: videos.count, pickerOffered: model.showsPicker)
        return VStack(alignment: .leading, spacing: 8) {
            // One line: what leads (the picker or the record chip), then the chips and the pin on the right edge,
            // all on one vertical centre. A narrow window puts the right-hand chips on a line of their own.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    lead(rows.lead, videos: videos)
                    chips
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        lead(rows.lead, videos: videos)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        chips
                    }
                }
            }
            if rows.chipsOnSecondRow { ChipRow(entries: videos) }
        }
        .padding(.init(top: 10, leading: AskMetrics.inset, bottom: 12, trailing: AskMetrics.inset))
        .frame(maxWidth: .infinity, alignment: .leading)
        // The window is moved by its header, wherever nothing else is.
        .background(Color.clear.contentShape(.rect).gesture(WindowDragGesture()))
    }

    @ViewBuilder private func lead(_ lead: AskLayout.HeaderRows.Lead, videos: [Entry]) -> some View {
        switch lead {
        case .picker:
            scopePicker
            Spacer(minLength: 0)
        case .chips:
            ChipRow(entries: videos)
        case .none:
            Spacer(minLength: 0)
        }
    }

    // MARK: Pending answers

    /// Other chats whose answer is being written or waits to be seen: one line each, a click opens it.
    @ViewBuilder
    private func strip(current: String) -> some View {
        let strip = AskLayout.strip(writing: assistant.writing, unseen: assistant.unseenChats, current: current)
        let _ = UIProbe.state("strip rows", "=\(strip.rows.count)")
        if !strip.rows.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(strip.rows.enumerated()), id: \.element.chat) { index, row in
                    StripLine(row: row, assistant: assistant, center: center, shortcut: "⌘\(index + 1)") {
                        model.openRecent(row.chat)
                    }
                }
                if strip.more > 0 {
                    Text("+\(strip.more)").font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                        .padding(.leading, AskMetrics.inset)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Answer

    private func answerCell(_ ids: [String], messages: [ChatMessage], streaming: Bool, busy: Bool) -> some View {
        let ceiling = AskLayout.ceiling(visibleHeight: model.visibleHeight)
        let height = AskLayout.answerHeight(content: contentHeight, previous: grown, busy: busy, ceiling: ceiling)
        let follows = AskLayout.scrollTarget(.contentGrew, streaming: busy, followsBottom: followsBottom) == .bottom
        let key = ScrollKey(
            chat: Conversation.id(for: ids), open: model.focusRequest,
            question: messages.last { $0.role == .user }?.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                answerContent(ids, messages: messages, streaming: streaming)
            }
            .scrollTargetLayout()
            .padding(.horizontal, AskMetrics.inset)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                let next = AskLayout.fit($0)
                guard next != contentHeight else { return }
                contentHeight = next
                UIProbe.log("ask content=\(Int(next))")
            }
        }
        .scrollPosition($position)
        .defaultScrollAnchor(follows ? .bottom : nil, for: .sizeChanges)
        .scrollIndicators(.automatic)
        .frame(height: height)
        #if DEBUG
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                model.answerFrame = $0
            }
        #endif
        .animation(Motion.settle, value: messages.count)
        .onChange(of: height) { _, now in
            grown = now
            UIProbe.log("ask height=\(Int(now)) content=\(Int(contentHeight)) ceiling=\(Int(ceiling)) busy=\(busy)")
        }
        .onChange(of: key.chat) { grown = 0 }
        .onChange(of: key, initial: true) { old, now in
            let event: AskLayout.ScrollEvent = old.chat == now.chat && old.open == now.open ? .questionAdded : .opened
            if AskLayout.scrollTarget(event, streaming: busy, followsBottom: followsBottom) == .lastQuestion {
                scroll(to: now.question)
            }
        }
        .onChange(of: model.scrollRequest?.token) {
            guard let request = model.scrollRequest else { return }
            position.scrollTo(edge: request.edge)
        }
        .onScrollGeometryChange(for: ScrollMetrics.self) {
            ScrollMetrics(
                offset: $0.contentOffset.y, content: $0.contentSize.height, viewport: $0.containerSize.height)
        } action: { _, now in
            atBottom = now.atBottom
            logScroll(now)
        }
        .onScrollPhaseChange { _, now in
            if now == .idle { followsBottom = atBottom }
        }
        .scrollProbe("chat.scroll")
    }

    /// Puts the top of the last question at the top of the area (the top of the chat when there is none).
    private func scroll(to question: UUID?) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            UIProbe.log("ask scroll-to question=\(question?.uuidString.prefix(8) ?? "none")")
            if let question { position.scrollTo(id: question, anchor: .top) } else { position.scrollTo(edge: .top) }
            try? await Task.sleep(for: .milliseconds(120))
            followsBottom = atBottom
        }
    }

    /// Debug builds: where the reading position settled, once it has been still for a moment.
    private func logScroll(_ metrics: ScrollMetrics) {
        #if DEBUG
            scrollLog += 1
            let token = scrollLog
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard token == scrollLog else { return }
                UIProbe.log(
                    "ask scroll offset=\(Int(metrics.offset)) content=\(Int(metrics.content)) viewport=\(Int(metrics.viewport)) bottom=\(metrics.atBottom)"
                )
            }
        #endif
    }

    @ViewBuilder
    private func answerContent(_ ids: [String], messages: [ChatMessage], streaming: Bool) -> some View {
        let question = assistant.waitingQuestion(ids)
        if ids.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Nothing to ask about yet").font(Typeface.heading).foregroundStyle(Palette.ink)
                Text("Nab a link, then ask about it here.")
                    .font(Typeface.body).foregroundStyle(Palette.inkTertiary)
            }
        } else if !messages.isEmpty || question != nil {
            let lastAnswer = messages.last { $0.role == .assistant }?.id
            ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                turn(
                    message, isLast: index == messages.count - 1,
                    next: messages.indices.contains(index + 1) ? messages[index + 1] : nil,
                    showsActions: message.id == lastAnswer, ids: ids, streaming: streaming)
            }
            if let question {
                QuestionBubble(text: question)
                ThinkingDots(
                    label: AskLayout.waitingLabel(
                        titles: ids.filter { center.entry($0)?.phase == .fetching }.compactMap {
                            center.entry($0)?.title
                        }))
            }
        } else {
            emptyState(ids, streaming: streaming)
        }
    }

    /// One turn of the chat. A failed note just above a question (a record that did not arrive in time) is a quiet
    /// line, not an error card.
    @ViewBuilder
    private func turn(
        _ message: ChatMessage, isLast: Bool, next: ChatMessage?, showsActions: Bool, ids: [String], streaming: Bool
    ) -> some View {
        if message.role == .assistant, message.failed, !isLast, next?.role == .user {
            Text(message.text).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
        } else {
            MessageView(
                message: message, isLast: isLast, streaming: streaming && isLast, assistant: assistant,
                entryIDs: ids, showsActions: showsActions)
        }
    }

    @ViewBuilder
    private func emptyState(_ ids: [String], streaming: Bool) -> some View {
        switch AskScope.emptyState(
            choosing: model.choosing, providerProblem: assistant.client.problem != nil,
            waiting: assistant.isWaiting(ids), busy: streaming)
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

    // MARK: Composer

    private func composer(_ ids: [String], busy: Bool) -> some View {
        let placeholder = (assistant.conversation(ids)?.messages.isEmpty ?? true) ? "Ask a question" : "Ask a follow-up"
        let canSend = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ids.isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Typeface.body)
                .foregroundStyle(Palette.ink)
                .lineLimit(1...AskMetrics.composerLines)
                .focused($composing)
                .onSubmit { send(ids) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.option) || press.modifiers.contains(.shift) else { return .ignored }
                    insertLineBreakAtCursor()
                    return .handled
                }
                .padding(.vertical, 14)
                .accessibilityLabel(placeholder)
            SendButton(stop: busy, enabled: busy || canSend, size: 32, neutralWhenIdle: true) {
                if busy { model.stop() } else { send(ids) }
            }
            .padding(.bottom, 8)
        }
        .padding(.leading, AskMetrics.inset)
        .padding(.trailing, 8)
        .frame(minHeight: 48)
        .background(Palette.raised, in: .rect(cornerRadius: Radius.cell, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.cell, style: .continuous).strokeBorder(Palette.line))
    }

    /// Return. While an answer is written or a question waits, the field keeps its text and the hints say why.
    private func send(_ ids: [String]) {
        if assistant.isStreaming(ids) || assistant.isWaiting(ids) {
            model.say("Wait for the answer, or stop it (⌘.)", for: AskMetrics.busyNotice)
            return
        }
        guard !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let (scope, pinned) = (model.scope, model.pinned != nil)
        if assistant.ask(model.draft, about: ids) {
            model.draft = ""
            model.didAsk(ids)
            model.sent(scope, pinned, ids.count)
        }
    }

    // MARK: Hints

    @ViewBuilder
    private func hints(chatIsEmpty: Bool, scopePickerVisible: Bool, busy: Bool, hasRecords: Bool, hasAnswer: Bool)
        -> some View
    {
        if let notice = model.notice {
            Text(notice)
                .font(Typeface.meta)
                .foregroundStyle(Palette.inkSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: HintMetrics.height)
                .accessibilityLabel(notice)
        } else {
            let hints = AskScope.hints(
                chatIsEmpty: chatIsEmpty, scopePickerVisible: scopePickerVisible, busy: busy, hasRecords: hasRecords,
                hasAnswer: hasAnswer)
            // The note about keeping on writing is the first thing a narrow row loses.
            let items =
                hints.map { HintItem(key: $0.key, label: $0.label, priority: HintFit.askPriority($0.key)) }
                + (busy
                    ? [HintItem(key: nil, label: "Keeps writing after you close", priority: HintFit.askOrder.count + 1)]
                    : [])
            HintRow(items: items)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hints.map(\.spoken).joined(separator: " "))
        }
    }
}

/// One line of the strip: where the other chat is, and its title.
private struct StripLine: View {
    let row: AskLayout.StripRow
    let assistant: Assistant
    let center: CaptureCenter
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let ids = assistant.entryIDs(ofChat: row.chat) ?? []
        let entries = ids.compactMap { center.entry($0) }
        let title = entries.count == 1 ? entries[0].title : "\(ids.count) items"
        let summary = assistant.conversation(ids)?.messages.last { $0.role == .user }?.isSummaryRequest ?? false
        let state = row.kind == .writing ? "Writing" : (summary ? "Summary ready" : "Answer ready")
        Button(action: action) {
            HStack(spacing: Space.s) {
                if row.kind == .writing {
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { index in
                            Circle().fill(Palette.accent).frame(width: 5, height: 5)
                                .pulsing(low: 0.25, duration: 0.55, delay: Double(index) * 0.18)
                        }
                    }
                } else {
                    Circle().fill(Palette.accent).frame(width: Space.s, height: Space.s)
                }
                Text("\(state) · \(title)")
                    .font(Typeface.meta)
                    .foregroundStyle(hovering ? Palette.ink : Palette.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: Space.s)
                Keycap(shortcut)
            }
            .padding(.horizontal, AskMetrics.inset)
            .frame(height: 28)
            .background(
                hovering ? Palette.hover : Palette.raised, in: .rect(cornerRadius: Radius.row, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .accessibilityLabel("\(title), \(state.lowercased())")
    }
}

/// The `Recent` chip: the latest chats, newest first, each with a small preview of its first record, the question
/// and, under it, the record's name and when.
private struct RecentMenu: View {
    let assistant: Assistant
    let center: CaptureCenter
    let pick: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    /// Bumped when covers finish loading, so the menu draws them.
    @State private var loadedCovers = 0

    var body: some View {
        let rows = AskLayout.recent(assistant.previews(entries: center.entries))
        let byID = Dictionary(center.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if !rows.isEmpty {
            MenuChip(title: "Recent") {
                ForEach(rows) { row in
                    Button {
                        pick(row.id)
                    } label: {
                        label(row, byID: byID)
                    }
                }
            }
            .help("Your latest chats")
            .task(id: rows.map(\.id)) {
                for row in rows {
                    for covers in PreviewRow.covers(of: row.entryIDs, in: byID)
                    where ThumbnailCache.cached(covers) == nil {
                        _ = await ThumbnailCache.image(covers)
                        loadedCovers += 1
                    }
                }
            }
            .onAppear { UIProbe.state("ask recent rows", "=\(rows.count) first=\(rows[0].title)") }
        }
    }

    @ViewBuilder private func label(_ row: ChatPreview, byID: [String: Entry]) -> some View {
        let title = AskLayout.clipped(PreviewRow.title(of: row), to: 52)
        let record = PreviewRow.recordName(of: row.entryIDs, in: byID)
        let second = PreviewRow.secondLine(name: record.name, more: record.more, when: PreviewRow.when(row.updatedAt))
            .text
        let state = assistant.streaming.contains(row.id) ? "… " : (assistant.unseen.contains(row.id) ? "● " : "")
        let covers = PreviewRow.covers(of: row.entryIDs, in: byID)
        if let image = PreviewImage.render(covers: covers, scheme: scheme) {
            Label {
                Text(state + title + "\n" + second)
            } icon: {
                Image(nsImage: image)
            }
        } else {
            Text(state + title + "\n" + second)
        }
    }
}

/// ⌘P: filled with the accent while the window is pinned.
private struct PinButton: View {
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: on ? "pin.fill" : "pin")
                .font(Typeface.icon)
                .foregroundStyle(on ? Palette.onAccent : (hovering ? Palette.ink : Palette.inkSecondary))
                .frame(width: 28, height: 28)
                .background(on ? Palette.accent : (hovering ? Palette.controlHover : Palette.control), in: .circle)
                .overlay(Circle().strokeBorder(on ? Color.clear : Palette.controlBorder))
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle())
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help(on ? "Unpin (⌘P)" : "Keep the window open (⌘P)")
        .accessibilityLabel(on ? "Unpin" : "Pin")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The records in scope on one line; those that do not fit are a "+N" badge.
private struct ChipRow: View {
    let entries: [Entry]
    @State private var widths: [String: CGFloat] = [:]
    @State private var available: CGFloat = 0

    var body: some View {
        let measured = entries.allSatisfy { widths[$0.id] != nil }
        let count =
            measured && available > 0
            ? AskLayout.visibleChipCount(
                widths: entries.map { widths[$0.id] ?? 0 }, available: available, spacing: AskMetrics.chipSpacing,
                badgeWidth: AskMetrics.chipBadgeWidth) : entries.count
        HStack(spacing: AskMetrics.chipSpacing) {
            ForEach(entries.prefix(count)) { VideoChip(entry: $0) }
            if count < entries.count {
                Text("+\(entries.count - count)")
                    .font(Typeface.meta)
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: AskMetrics.chipBadgeWidth, height: 28)
                    .background(Palette.raised, in: .capsule)
                    .overlay(Capsule().strokeBorder(Palette.line))
                    .accessibilityLabel("\(entries.count - count) more")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 28)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            available = $0
        }
        .overlay(alignment: .leading) {
            // The chips' own widths, measured out of sight.
            HStack(spacing: AskMetrics.chipSpacing) {
                ForEach(entries) { entry in
                    VideoChip(entry: entry)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            widths[entry.id] = $0
                        }
                }
            }
            .fixedSize()
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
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
