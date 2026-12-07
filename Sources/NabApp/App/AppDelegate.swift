import AppKit
import Carbon.HIToolbox
import NabAI
import NabCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let center = CaptureCenter()
    private lazy var assistant = Assistant(center: center)
    private var status: StatusController!
    private var rack: RackController!
    private var library: LibraryWindowController?
    private lazy var askWindow = AskWindowController(
        center: center, assistant: assistant,
        // ⌘O carries the conversation over, so even one video opens on its chat rather than its transcript.
        openLibrary: { [weak self] ids in self?.libraryWindow().show(select: ids, chat: true) },
        openVideo: { [weak self] id, seconds in self?.libraryWindow().showVideo(id, at: seconds) },
        iconAnchor: { [weak self] in self?.status.anchorRect })

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if assistant.hasPendingWork, !confirmQuit() { return .terminateCancel }
        // Removals still waiting for an Undo are deleted now; the app closes when the disk has them (T4.6).
        guard assistant.hasPendingRemovals || center.removals.isEmpty == false else { return .terminateNow }
        Task {
            await assistant.flushRemovals()
            await center.flushRemovals()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Whether to quit while an answer is still being written.
    private func confirmQuit() -> Bool {
        #if DEBUG
            if ProcessInfo.processInfo.environment["NAB_NO_QUIT_CONFIRM"] == "1" { return true }
        #endif
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "An answer is still being written. Quit anyway?"
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if FrameProbe.enabled {
            FileHandle.standardError.write(
                Data("[frames] probe on, screen \(NSScreen.main?.maximumFramesPerSecond ?? 0) Hz\n".utf8))
        }
        NSApp.mainMenu = MainMenu.make()
        status = StatusController(
            center: center, assistant: assistant,
            actions: .init(
                nabFrontTab: { [weak self] in self?.nabFrontTab() },
                pasteLinks: { [weak self] in self?.center.pasteLinks() },
                exportTray: { [weak self] in self.map { Exporter.save($0.center.trayCaptures) } },
                openLibrary: { [weak self] id in self?.showLibrary(select: id) },
                summarize: { [weak self] ids in self?.summarize(ids) },
                ask: { [weak self] ids in self?.ask(ids) },
                openChat: { [weak self] ids in self?.ask(ids) },
                openAnswers: { [weak self] in self?.libraryWindow().showAnswers() },
                openSession: { [weak self] in self?.libraryWindow().showCurrentSession() },
                openSettings: { [weak self] in self?.showSettings() },
                copyAll: { [weak self] in self?.center.copySession() },
                newSession: { [weak self] in self?.center.closeSession(announce: true) },
                openWelcome: { [weak self] in
                    self?.askWindow.close()
                    self?.libraryWindow().showWelcome()
                }))
        assistant.openSettings = { [weak self] in self?.showSettings() }
        assistant.isShown = { [weak self] chat in
            guard let self else { return false }
            return askWindow.shows(chat: chat) || library?.shows(chat: chat) == true
        }
        assistant.seen = { [weak self] chat in
            if self?.center.toast?.answer?.chat == chat { self?.center.dismissToast() }
        }
        assistant.answerEnded = { [weak self] chat, failed in self?.answerEnded(chat: chat, failed: failed) }
        PlaybackRouter.shared.title = { [weak self] id in self?.center.entry(id)?.title }
        PlaybackRouter.shared.showInLibrary = { [weak self] id, seconds in
            self?.libraryWindow().showVideo(id, at: seconds)
        }
        rack = RackController(
            center: center, assistant: assistant, anchor: { [weak self] in self?.status.anchorRect },
            openLibrary: { [weak self] id in self?.showLibrary(select: id) },
            openSession: { [weak self] in self?.libraryWindow().showCurrentSession() },
            ask: { [weak self] ids in self?.ask(ids) },
            openAnswer: { [weak self] answer in self?.openAnswerCard(answer) },
            dismissAnswer: { [weak self] answer in self?.dismissAnswerCard(answer) })
        registerShortcuts()
        Task {
            await center.load()
            #if DEBUG
                FileHandle.standardError.write(Data("Nab keychain service: \(Keychain.service)\n".utf8))
                // Debug builds only: `NAB_OPEN='nab://…'` handles that URL as if it had been opened. Several URLs,
                // separated by spaces, are handled `NAB_OPEN_GAP` seconds apart (default 1.5): a scripted walk.
                let env = ProcessInfo.processInfo.environment
                let gap = env["NAB_OPEN_GAP"].flatMap(Double.init) ?? 1.5
                // `shortcut:<name>` (nab, copy, summarize, close) runs that global shortcut's handler instead;
                // `ask:…`, `lib:…` and `panel:…` drive a surface's own events (see `runHook`), `wait:<s>` pauses.
                for (index, raw) in (env["NAB_OPEN"] ?? "").split(separator: " ").enumerated() {
                    if index > 0 { try? await Task.sleep(for: .seconds(gap)) }
                    UIProbe.log("hook \(raw)")
                    if raw.hasPrefix("shortcut:") {
                        runShortcut(String(raw.dropFirst("shortcut:".count)))
                    } else if raw.hasPrefix("wait:"), let seconds = Double(raw.dropFirst("wait:".count)) {
                        try? await Task.sleep(for: .seconds(seconds))
                    } else if ["ask:", "lib:", "panel:", "chip:"].contains(where: raw.hasPrefix) {
                        runHook(String(raw))
                    } else if let url = URL(string: String(raw)) {
                        application(NSApp, open: [url])
                    }
                }
            #endif
        }
    }

    private func registerShortcuts() {
        let shortcuts = ShortcutStore.shared
        shortcuts.onRegistered = { [weak self] in
            self?.center.shortcutAvailable = ShortcutStore.shared.isActive(.nab)
        }
        shortcuts.install(handlers: [
            .nab: { [weak self] in self?.nabFrontTab() },
            .copySession: { [weak self] in self?.center.copySession() },
            .summarize: { [weak self] in self?.askShortcut() },
            .newSession: { [weak self] in self?.center.closeSession(announce: true) },
        ])
    }

    /// ⌃⌥S. With the window on screen it closes. Otherwise, in order (T2.3): the front tab's record (nabbed like ⌃⌥N
    /// does, no copy, and quiet when it is already in the library); else the newest chat with an answer being written
    /// or not yet seen; else the session or the latest record. The window opens on that chat as it was; nothing is
    /// sent.
    private func askShortcut() {
        if askWindow.presence != .hidden { return askWindow.handle(.shortcut) }
        Task {
            let front = await center.nabFrontTabForAsk()
            switch AskScope.shortcutTarget(
                frontTab: front, writing: assistant.writing, unseen: assistant.unseenChats)
            {
            case .entry(let id):
                askWindow.show(focus: id, holdsSummary: true)
            case .conversation(let chat):
                if let ids = assistant.entryIDs(ofChat: chat), !ids.isEmpty {
                    askWindow.show(ids: ids, holdsSummary: true)
                } else {
                    ask(center.sessionSummaryIDs())
                }
            case .session:
                ask(center.sessionSummaryIDs())
            }
        }
    }

    /// An answer ended. When no surface shows its chat (`Assistant` left it unseen), the rack says so.
    private func answerEnded(chat: String, failed: Bool) {
        guard assistant.unseenChats.contains(chat), let ids = assistant.entryIDs(ofChat: chat), !ids.isEmpty else {
            return
        }
        let summary = assistant.conversation(ids)?.messages.last { $0.role == .user }?.isSummaryRequest ?? false
        center.showAnswerCard(chat: chat, entryIDs: ids, summary: summary, failed: failed)
    }

    /// A tap on the answer card: the Ask window opens on that chat (it marks the answer seen).
    private func openAnswerCard(_ answer: CaptureCenter.Toast.Answer) {
        center.dismissToast()
        askWindow.show(ids: answer.ids, holdsSummary: true)
    }

    /// The card's ✕: the answer counts as seen.
    private func dismissAnswerCard(_ answer: CaptureCenter.Toast.Answer) {
        assistant.markSeen(answer.chat)
        center.dismissToast()
    }

    #if DEBUG
        private func runShortcut(_ name: String) {
            // A scripted shortcut never reads the browser of the person at the Mac (K3).
            guard ProcessInfo.processInfo.environment["NAB_FRONT_TAB"] != nil else {
                return UIProbe.log("hook refused=shortcut:\(name) reason=no NAB_FRONT_TAB")
            }
            switch name {
            case "nab": nabFrontTab()
            case "copy": center.copySession()
            case "summarize": askShortcut()
            case "close": center.closeSession(announce: true)
            default: break
            }
        }

        /// Debug hooks read only from `NAB_OPEN`, never from a `nab://` link: `ask:<event>` reaches the Ask window,
        /// `lib:<event>` the library window, `panel:open` opens the menu bar panel, `panel:answer:<n>` presses the n-th row of its Answers cell and `panel:key:<n>` types ⌘n in the open panel; `chip:hover:<n>`, `chip:press:<n>`, `chip:active:<n>`, `chip:rest:<n>` hold the n-th timecode chip of an answer in a state. Text after a second colon is percent-decoded.
        private func runHook(_ raw: String) {
            let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return }
            switch (parts[0], parts[1]) {
            case ("ask", "card"):
                if let answer = center.toast?.answer { openAnswerCard(answer) } else { UIProbe.log("hook no=ask:card") }
            case ("ask", "card:dismiss"):
                if let answer = center.toast?.answer {
                    dismissAnswerCard(answer)
                } else {
                    UIProbe.log("hook no=ask:card:dismiss")
                }
            case ("ask", let event): askWindow.simulate(event)
            case ("lib", let event): libraryWindow().simulate(event)
            case ("panel", "open"): status.show()
            case ("panel", let event) where ["down", "up", "return"].contains(event):
                status.simulateRowKey(event)
            case ("panel", let event) where event.hasPrefix("answer:"):
                status.simulateAnswer(Int(event.dropFirst("answer:".count)) ?? 0)
            case ("panel", let event) where event.hasPrefix("key:"):
                status.simulateAnswer((Int(event.dropFirst("key:".count)) ?? 1) - 1, key: true)
            case ("chip", let event): ChipDriver.shared.apply(event)
            default: UIProbe.log("hook unknown=\(raw)")
            }
        }
    #endif

    /// `nab://front` does what the shortcut does; `nab://add?url=…` adds links; `nab://chat?url=…` adds them and
    /// opens the floating AI window on them once they are fetched; `nab://copy` copies the open session's context;
    /// `nab://summarize` opens that window on the session; `nab://ask` opens it on the current scope with the field
    /// focused, and `nab://ask?q=<text>` pre-fills the field with that text. A link can come from any web page, so
    /// none of these sends anything: the user presses Summarize or Return (⌃⌥S and the Ask AI buttons open the
    /// same window and wait too). `nab://close` starts a fresh session; `nab://menu` opens the menu bar panel; `nab://library`
    /// opens the window, `nab://library?id=<entry>` a video and `nab://library?session=current` the session's chat;
    /// `nab://settings` opens the settings page; `nab://search?q=<text>` opens the ⌘K palette with that text.
    /// Other tools (Shortcuts, Raycast, scripts, agents) can drive Nab through these.
    func application(_ application: NSApplication, open urls: [URL]) {
        // Timecode links that arrive from outside (another app or page).
        for citation in urls.compactMap(Citation.init(url:)) {
            if askWindow.isVisible { askWindow.open(citation) } else { libraryWindow().open(citation) }
        }
        for url in urls where url.scheme == "nab" {
            let links =
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .filter { $0.name == "url" }.compactMap(\.value).joined(separator: "\n") ?? ""
            switch url.host() {
            case "front": nabFrontTab()
            case "add": center.add(linksIn: links)
            case "chat":
                Task {
                    // A short link names its item only after one request, so the ids come after expanding.
                    var resolved: [URL] = []
                    for url in center.registry.links(in: links) {
                        resolved.append((try? await center.registry.expand(url)) ?? url)
                    }
                    let ids = resolved.compactMap { center.registry.match($0)?.entryID }
                    center.add(linksIn: resolved.map(\.absoluteString).joined(separator: "\n"))
                    await center.waitForFetches(ids)
                    summarize(ids.filter { center.entry($0)?.capture != nil }, fromLink: true)
                }
            case "copy": center.copySession()
            case "summarize": summarize(center.sessionSummaryIDs(), fromLink: true)
            case "ask":
                let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "q" }?.value
                askWindow.show(draft: AskScope.draft(fromLinkText: text), holdsSummary: true)
            case "close": center.closeSession(announce: true)
            case "menu": status.show()
            case "library":
                libraryWindow().open(link: url)
            case "settings": showSettings()
            case "search":
                let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "q" }?.value
                libraryWindow().showSearch(query: text ?? "")
            default: break
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showLibrary(select: nil) }
        return true
    }

    private func nabFrontTab() {
        Task { await center.nabFrontTab() }
    }

    func showLibrary(select id: String?) {
        libraryWindow().show(select: id.map { [$0] } ?? [])
    }

    /// The Ask AI buttons: the window opens on `ids` and waits for a question or a press on Summarize. With no AI to
    /// ask yet the buttons read "Set up AI" and the window opens on the chooser, which a held summary would skip (U-33).
    private func ask(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        askWindow.show(ids: ids, holdsSummary: !assistant.needsProviderChoice)
    }

    private func summarize(_ ids: [String], fromLink: Bool = false) {
        guard !ids.isEmpty else { return }
        askWindow.show(ids: ids, holdsSummary: fromLink)
    }

    private func libraryWindow() -> LibraryWindowController {
        if let library { return library }
        let created = LibraryWindowController(center: center, assistant: assistant)
        created.askInWindow = { [weak self] ids in self?.summarize(ids) }
        library = created
        return created
    }

    /// A Library menu item: the library window does it when it is the one in front.
    @objc func libraryCommand(_ item: NSMenuItem) {
        guard let command = LibraryCommand(rawValue: item.tag) else { return }
        library?.perform(command)
    }

    @objc func showSettings() {
        askWindow.close()
        libraryWindow().showSettings()
    }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(libraryCommand(_:)), let command = LibraryCommand(rawValue: item.tag) else {
            return true
        }
        return library?.canPerform(command) ?? false
    }
}

enum MainMenu {
    /// Menus exist only while the library window is open, but text editing (⌘C, ⌘V, ⌘A) needs them.
    @MainActor static func make() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(
            withTitle: "About Nab", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""
        )
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Nab", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Nab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: app, title: "Nab")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu: edit, title: "Edit")

        let library = NSMenu(title: "Library")
        for command in LibraryCommand.allCases {
            if [.remove, .back, .toggleSidebar].contains(command) { library.addItem(.separator()) }
            let item = NSMenuItem(
                title: command.title, action: #selector(AppDelegate.libraryCommand(_:)), keyEquivalent: command.key)
            item.keyEquivalentModifierMask = command.modifiers
            item.tag = command.rawValue
            library.addItem(item)
        }
        main.addItem(submenu: library, title: "Library")
        UIProbe.log("menu Library=[\(LibraryCommand.allCases.map(\.label).joined(separator: ", "))]")

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu: window, title: "Window")
        return main
    }
}

extension NSMenu {
    fileprivate func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}
