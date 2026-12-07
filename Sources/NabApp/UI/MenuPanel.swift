import AppKit
import Carbon.HIToolbox
import NabAI
import NabCore
import SwiftUI

/// The menu bar icon and the panel it opens.
@MainActor
final class StatusController {
    struct Actions {
        let nabFrontTab: () -> Void
        let pasteLinks: () -> Void
        let exportTray: () -> Void
        let openLibrary: (String?) -> Void
        /// Opens the library's chat on these entries and summarizes them.
        let summarize: ([String]) -> Void
        /// The Ask AI button: opens the question window on these entries and waits for a question.
        let ask: ([String]) -> Void
        /// A row of the Answers cell: opens the question window on that chat and waits for a question.
        let openChat: ([String]) -> Void
        /// "All ›" in the Answers cell: the library, on its answers.
        let openAnswers: () -> Void
        /// "+N more" under the session's records: the library on the open session.
        let openSession: () -> Void
        let openSettings: () -> Void
        let copyAll: () -> Void
        let newSession: () -> Void
        /// The right-click menu's "Welcome…"; the panel itself never shows it.
        var openWelcome: () -> Void = {}
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let center: CaptureCenter
    private let assistant: Assistant
    private var panel: FloatingPanel!
    private var monitors: [Any] = []
    /// The row ↑ and ↓ have picked while the panel is open (U-15).
    private let keys = PanelKeys()
    private let light = CAShapeLayer()
    /// The unseen-answer dot (T3.1): a steady lime dot at the icon's lower right.
    private let dot = CAShapeLayer()
    private var lastInFlight = 0
    private var iconWidth = Glyph.width
    private let actions: Actions
    private var appliedStyle = StatusController.iconStyle

    init(center: CaptureCenter, assistant: Assistant, actions: Actions) {
        self.center = center
        self.assistant = assistant
        self.actions = actions
        item.button?.image = Self.makeIcon(count: 0, fetching: false)
        item.button?.setAccessibilityLabel("Nab")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        NotificationCenter.default.addObserver(
            self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
        installLight()
        panel = FloatingPanel(
            size: NSSize(width: PanelMetrics.width, height: PanelMetrics.height(rows: 0, answers: 0)),
            cornerRadius: Radius.ring
        ) {
            MenuPanelView(
                center: center, assistant: assistant, keys: keys,
                actions: Actions(
                    nabFrontTab: { [weak self] in
                        self?.close()
                        actions.nabFrontTab()
                    },
                    pasteLinks: { [weak self] in
                        self?.close()
                        actions.pasteLinks()
                    },
                    exportTray: { [weak self] in
                        self?.close()
                        actions.exportTray()
                    },
                    openLibrary: { [weak self] id in
                        self?.close()
                        actions.openLibrary(id)
                    },
                    summarize: { [weak self] ids in
                        self?.close()
                        actions.summarize(ids)
                    },
                    ask: { [weak self] ids in
                        self?.close()
                        actions.ask(ids)
                    },
                    openChat: { [weak self] ids in
                        self?.close()
                        actions.openChat(ids)
                    },
                    openAnswers: { [weak self] in
                        self?.close()
                        actions.openAnswers()
                    },
                    openSession: { [weak self] in
                        self?.close()
                        actions.openSession()
                    },
                    openSettings: { [weak self] in
                        self?.close()
                        actions.openSettings()
                    },
                    copyAll: { [weak self] in
                        self?.close()
                        actions.copyAll()
                    },
                    newSession: { [weak self] in
                        self?.close()
                        actions.newSession()
                    }))
        }
        observe { [weak self] in
            guard let self else { return }
            let answers = self.assistant.panelAnswers(entries: self.center.entries).count
            let height = PanelMetrics.height(rows: self.center.tray.count, answers: answers)
            UIProbe.state("panel", " answers=\(answers) height=\(Int(height))")
            self.panel.setHeight(height)
        }
        observe { [weak self] in
            guard let self else { return }
            self.updateLight(inFlight: self.center.inFlight + self.assistant.streaming.count)
        }
        observe { [weak self] in
            guard let self else { return }
            self.updateBadge(count: self.center.session.count, fetching: self.isBusy)
        }
        observe { [weak self] in
            guard let self else { return }
            self.updateDot(shown: !self.assistant.unseen.isEmpty && !self.isBusy)
        }
    }

    /// A capture is being read or an answer is being written: the icon's light breathes.
    private var isBusy: Bool { center.inFlight > 0 || !assistant.streaming.isEmpty }

    /// The icon's rect on screen; toasts hang from it.
    var anchorRect: NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Left click toggles the panel; right click and ⌃-click open the menu.
    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            isShown ? close() : open()
        }
    }

    private func showMenu() {
        close()
        guard let button = item.button else { return }
        let style = Self.iconStyle
        let menu = NSMenu()
        for (title, value) in [("Icon Color", MenuBarIconStyle.color), ("Monochrome Icon", .mono)] {
            let entry = NSMenuItem(title: title, action: #selector(pickStyle(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = value.rawValue
            entry.state = style == value ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        for (title, selector) in [("Settings…", #selector(openSettingsItem)), ("Welcome…", #selector(openWelcomeItem))]
        {
            let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Nab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func pickStyle(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.representedObject as? String, forKey: Self.styleKey)
    }

    @objc private func openSettingsItem() { actions.openSettings() }
    @objc private func openWelcomeItem() { actions.openWelcome() }

    // MARK: Icon style

    static let styleKey = "menubar.iconStyle"
    private static var iconStyle: MenuBarIconStyle {
        MenuBarIconStyle(stored: UserDefaults.standard.string(forKey: styleKey))
    }

    /// Redraws the icon the moment the style changes, from the menu or from Settings.
    @objc private func defaultsChanged() {
        let style = Self.iconStyle
        guard style != appliedStyle else { return }
        appliedStyle = style
        updateBadge(count: center.session.count, fetching: isBusy)
        light.fillColor = lightColor(fetching: isBusy)
        dot.fillColor = lightColor(fetching: true)
    }

    /// A panel on its way out counts as closed, so the next click or `nab://menu` opens it again.
    private var isShown: Bool { panel.isVisible && !panel.isClosing }

    /// ↑, ↓ and ↩ over the panel's rows: the Answers rows first, then the session's visible records.
    private func handleRowKey(_ key: Int) -> Bool {
        let answers = assistant.panelAnswers(entries: center.entries).prefix(PanelLayout.maxAnswerRows)
        let records = center.tray.prefix(PanelLayout.visibleTrayRows)
        let rows = PanelLayout.keyRows(answers: answers.count, tray: records.count)
        switch key {
        case kVK_DownArrow, kVK_UpArrow:
            guard rows > 0 else { return false }
            keys.row = PanelLayout.step(from: keys.row, by: key == kVK_DownArrow ? 1 : -1, rows: rows)
            UIProbe.log("panel key row=\(keys.row.map(String.init) ?? "none") of=\(rows)")
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard let row = keys.row, row < rows else { return false }
            if row < answers.count { return openAnswer(at: row) }
            let entry = records[records.startIndex + row - answers.count]
            close()
            actions.openLibrary(entry.id)
            return true
        default:
            return false
        }
    }

    /// Opens the chat of the n-th (0-based) row of the Answers cell, as a click on it or ⌘1…⌘3 would.
    @discardableResult
    private func openAnswer(at index: Int) -> Bool {
        let rows = assistant.panelAnswers(entries: center.entries)
        guard rows.indices.contains(index) else { return false }
        close()
        actions.openChat(rows[index].entryIDs)
        return true
    }

    #if DEBUG
        /// `panel:down`, `panel:up`, `panel:return`: the arrow keys and ↩ over the open panel's rows.
        func simulateRowKey(_ name: String) {
            guard isShown else { return UIProbe.log("hook refused=panel:\(name) reason=panel closed") }
            let key = name == "down" ? kVK_DownArrow : name == "up" ? kVK_UpArrow : kVK_Return
            if !handleRowKey(key) { UIProbe.log("hook refused=panel:\(name) reason=no row") }
        }

        /// The `panel:answer:<n>` hook (a click on row n) and `panel:key:<n>` (⌘n, only with the panel open).
        func simulateAnswer(_ index: Int, key: Bool = false) {
            if key, !isShown { return UIProbe.log("hook refused=panel:key:\(index + 1) reason=panel closed") }
            if !openAnswer(at: index) { UIProbe.log("hook refused=panel:answer:\(index) reason=no such row") }
        }
    #endif

    /// Opens the panel if it is closed (`nab://menu`).
    func show() {
        if !isShown { open() }
    }

    private func open() {
        removeMonitors()
        if !panel.isVisible { panel.place(below: anchorRect) }
        keys.row = nil
        panel.present()
        panel.makeKey()
        if !UIProbe.ignoresOutsideClicks {
            monitors.append(
                NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                    MainActor.assumeIsolated { self?.close() }
                } as Any)
        }
        monitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Only the panel's own Esc; in the library or the floating window it belongs to them.
                if event.keyCode == UInt16(kVK_Escape), event.window === self?.panel {
                    self?.close()
                    return nil
                }
                // ↑ and ↓ pick a row of the Answers and session cells, ↩ opens it (U-15).
                if event.window === self?.panel,
                    event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                    self?.handleRowKey(Int(event.keyCode)) == true
                {
                    return nil
                }
                // ⌘1…⌘3 open the Answers rows (T3.2).
                if event.window === self?.panel,
                    event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                    let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }),
                    (1...PanelLayout.maxAnswerRows).contains(digit),
                    self?.openAnswer(at: digit - 1) == true
                {
                    return nil
                }
                return event
            } as Any)
    }

    private func close() {
        removeMonitors()
        panel.dismiss()
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    // MARK: Icon

    /// The app icon's mark on an 18 pt tall canvas: two quotes with their tails, the left one lime and the
    /// right one in the menu bar's ink. Coordinates are the board's 64-unit mark, drawn y down.
    private enum Glyph {
        static let width: CGFloat = 16
        static let height: CGFloat = 18
        /// 44 units of mark (head edge to head edge, both quotes) fit 15.84 pt.
        static let scale: CGFloat = 0.36
        /// Where the mark starts in the 64-unit space, and its vertical middle.
        static let originX: CGFloat = 11.5
        static let middleY: CGFloat = 32.5

        /// One quote (a round head flowing into a tapered tail) as a filled path; `side` 0 is the left one,
        /// 1 the right. `flipped` mirrors y for layers whose y axis points down.
        static func quote(side: Int, flipped: Bool = false) -> CGPath {
            let cx = 21.5 + CGFloat(side) * 24
            let cy: CGFloat = 25
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cx - 10, y: cy))
            path.addArc(
                center: CGPoint(x: cx, y: cy), radius: 10, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            path.addCurve(
                to: CGPoint(x: cx - 13, y: cy + 25), control1: CGPoint(x: cx + 10, y: cy + 11),
                control2: CGPoint(x: cx + 4, y: cy + 19.5))
            path.addCurve(
                to: CGPoint(x: cx - 10, y: cy), control1: CGPoint(x: cx - 7, y: cy + 16),
                control2: CGPoint(x: cx - 10, y: cy + 10))
            path.closeSubpath()
            let d = flipped ? scale : -scale
            var transform = CGAffineTransform(
                a: scale, b: 0, c: 0, d: d, tx: -originX * scale, ty: height / 2 - d * middleY)
            return path.copy(using: &transform) ?? path
        }
    }

    /// The lime for the menu bar, resolved when drawing: the dark-bar lime on dark, the darker lime-ink on
    /// light, so the mark stays readable on either.
    private static func markLime(dark: Bool) -> NSColor {
        dark ? Palette.nsAccent : Palette.nsAccentInk
    }

    /// The icon, with the session's video count drawn to its right when there is one. Colored, it is not a
    /// template: the handler resolves colors for whichever menu bar it is drawn on. Mono is a template. While fetching, the left quote is left
    /// out because the breathing light layer draws it.
    private static func makeIcon(count: Int, fetching: Bool) -> NSImage {
        let mono = iconStyle == .mono
        let digits = NSAttributedString(
            string: "\(count)",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)])
        let textWidth = count > 0 ? ceil(digits.size().width) : 0
        let width = Glyph.width + (count > 0 ? 4 + textWidth : 0)
        let image = NSImage(size: NSSize(width: width, height: Glyph.height), flipped: false) { _ in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            if !fetching {
                context.addPath(Glyph.quote(side: 0))
                context.setFillColor((mono ? NSColor.black : markLime(dark: dark)).cgColor)
                context.fillPath()
            }
            context.addPath(Glyph.quote(side: 1))
            context.setFillColor((mono ? NSColor.black : NSColor.labelColor).cgColor)
            context.fillPath()
            if count > 0 {
                let ink = NSMutableAttributedString(attributedString: digits)
                ink.addAttribute(
                    .foregroundColor, value: mono ? NSColor.black : NSColor.labelColor,
                    range: NSRange(location: 0, length: ink.length))
                ink.draw(at: NSPoint(x: Glyph.width + 4, y: (Glyph.height - ink.size().height) / 2))
            }
            return true
        }
        // Mono is a template: the menu bar tints it white on a dark bar and black on a light one.
        image.isTemplate = mono
        return image
    }

    private func updateBadge(count: Int, fetching: Bool) {
        guard let button = item.button else { return }
        let image = Self.makeIcon(count: count, fetching: fetching)
        iconWidth = image.size.width
        item.length = count > 0 ? NSStatusItem.variableLength : NSStatusItem.squareLength
        button.image = image
        var label = count > 0 ? "Nab, \(count) in session" : "Nab"
        if !assistant.streaming.isEmpty {
            label += ", writing an answer"
        } else if !assistant.unseen.isEmpty {
            label += ", answer ready"
        }
        button.setAccessibilityLabel(label)
        // The button resizes on the next layout pass; the light follows the image, which stays centred.
        DispatchQueue.main.async { [weak self] in self?.placeLight() }
    }

    /// The light is the left quote itself: it breathes while fetches run, and flashes in the menu bar's ink
    /// when the last one lands.
    private func installLight() {
        guard let button = item.button else { return }
        button.wantsLayer = true
        light.opacity = 0
        placeLight()
        button.layer?.addSublayer(light)
        dot.opacity = 0
        button.layer?.addSublayer(dot)
    }

    /// The image sits centred in the button; the layer shares the button's axes, which may point down.
    private func placeLight() {
        guard let button = item.button else { return }
        let b = button.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.frame = CGRect(
            x: b.midX - iconWidth / 2, y: b.midY - Glyph.height / 2, width: Glyph.width, height: Glyph.height)
        light.path = Glyph.quote(side: 0, flipped: button.isFlipped)
        light.fillColor = lightColor(fetching: true)
        let size = PanelMetrics.dotSize
        let left = b.midX - iconWidth / 2
        dot.frame = CGRect(
            x: left + Glyph.width - size + 1,
            y: button.isFlipped ? b.midY + Glyph.height / 2 - size : b.midY - Glyph.height / 2,
            width: size, height: size)
        dot.path = CGPath(ellipseIn: CGRect(origin: .zero, size: dot.frame.size), transform: nil)
        dot.fillColor = lightColor(fetching: true)
        CATransaction.commit()
    }

    /// The dot shows while an answer waits unseen; a writing answer's breathing light takes precedence over it.
    private func updateDot(shown: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.opacity = shown ? 1 : 0
        CATransaction.commit()
    }

    private func lightColor(fetching: Bool) -> CGColor {
        var color = Palette.nsAccent.cgColor
        let mono = Self.iconStyle == .mono
        let appearance = item.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            color = (fetching && !mono ? Self.markLime(dark: dark) : NSColor.labelColor).cgColor
        }
        return color
    }

    private func updateLight(inFlight: Int) {
        defer { lastInFlight = inFlight }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if inFlight > 0 {
            light.fillColor = lightColor(fetching: true)
            let still = LightMotion.reduceMotion
            if light.opacity == 0 {
                light.opacity = 1
                if !still {
                    let pop = WindowMotion.layerSpring(
                        response: WindowMotion.popResponse, damping: WindowMotion.popDamping)
                    pop.keyPath = "transform.scale"
                    pop.fromValue = 0.6
                    pop.toValue = 1
                    light.add(pop, forKey: "pop")
                }
            }
            if still {
                light.removeAnimation(forKey: "breathe")
            } else if light.animation(forKey: "breathe") == nil {
                light.add(LightMotion.breathe(), forKey: "breathe")
            }
        } else if lastInFlight > 0 {
            light.removeAnimation(forKey: "breathe")
            light.fillColor = lightColor(fetching: false)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.beginTime = CACurrentMediaTime() + 0.4
            fade.duration = 0.15
            fade.fillMode = .backwards
            light.opacity = 0
            light.add(fade, forKey: "fade")
        }
        CATransaction.commit()
    }
}

// MARK: Answers

/// One chat of the Answers cell.
struct PanelAnswer: Identifiable, Equatable {
    let id: String
    let entryIDs: [String]
    let title: String
    let subtitle: PreviewRow.SecondLine
    let phase: PanelLayout.AnswerPhase
    /// The covers of the records the row's preview shows.
    let covers: [[URL]]
}

extension Assistant {
    /// The chats the panel's Answers cell lists: those being written, then those not yet seen, then the newest.
    func panelAnswers(entries: [Entry], now: Date = .now) -> [PanelAnswer] {
        let previews = Dictionary(
            self.previews(entries: entries).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chats = PanelLayout.answerChats(
            writing: writing, unseen: unseenChats, recent: conversations.map(\.id))
        return chats.compactMap { chat in
            guard let preview = previews[chat] else { return nil }
            let phase: PanelLayout.AnswerPhase
            if streaming.contains(chat) {
                phase = .writing
            } else if unseen.contains(chat) {
                phase = conversation(preview.entryIDs)?.messages.last?.failed == true ? .failed : .unseen
            } else {
                phase = .read
            }
            let status: String? =
                switch phase {
                case .writing: "Writing"
                case .failed: "Failed"
                case .unseen, .read: nil
                }
            let record = PreviewRow.recordName(of: preview.entryIDs, in: byID)
            return PanelAnswer(
                id: chat, entryIDs: preview.entryIDs, title: PreviewRow.title(of: preview),
                subtitle: PreviewRow.secondLine(
                    name: record.name, more: record.more,
                    when: phase == .writing ? nil : PreviewRow.when(preview.updatedAt), status: status),
                phase: phase, covers: PreviewRow.covers(of: preview.entryIDs, in: byID))
        }
    }
}

// MARK: Panel

/// The row the arrow keys picked in the menu bar panel; nil until one is pressed.
@MainActor @Observable final class PanelKeys {
    var row: Int?
}

private struct MenuPanelView: View {
    let center: CaptureCenter
    let assistant: Assistant
    let keys: PanelKeys
    let actions: StatusController.Actions

    var body: some View {
        let tray = center.tray
        let answers = assistant.panelAnswers(entries: center.entries)
        VStack(spacing: PanelMetrics.gap) {
            if !answers.isEmpty {
                cell(
                    AnswersCell(answers: answers, keyed: keys.row, actions: actions),
                    height: PanelMetrics.answersHeight(rows: answers.count))
            }
            cell(
                SessionCell(
                    center: center, assistant: assistant, tray: tray,
                    keyed: keys.row.map { $0 - min(answers.count, PanelLayout.maxAnswerRows) }, actions: actions),
                height: PanelMetrics.sessionHeight(rows: tray.count))
            actionButtons(tray)
                .frame(height: PanelMetrics.actionsHeight)
            menu(sessionEmpty: tray.isEmpty)
                .frame(height: PanelMetrics.menuHeight(sessionEmpty: tray.isEmpty))
        }
        .padding(PanelMetrics.ring)
        .frame(width: PanelMetrics.width)
        .ring()
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(Motion.settle, value: tray.count)
        .animation(Motion.settle, value: answers.count)
    }

    private func cell(_ content: some View, height: CGFloat) -> some View {
        content
            .frame(height: height)
            .background(Palette.raised, in: .rect(cornerRadius: Radius.cell, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.cell, style: .continuous).strokeBorder(Palette.line))
    }

    private func actionButtons(_ tray: [Entry]) -> some View {
        let ready = tray.contains { $0.capture != nil }
        let shortcuts = ShortcutStore.shared
        func key(_ action: ShortcutAction) -> KeyCombo? {
            shortcuts.isActive(action) ? shortcuts.combo(for: action) : nil
        }
        return HStack(spacing: PanelMetrics.gap) {
            if tray.isEmpty {
                // Nothing in the session: the two ways to start one take the place of the session's actions.
                NabButton(
                    "Nab the tab in front", combo: key(.nab), kind: .primary, size: .tile, action: actions.nabFrontTab)
                NabButton("Paste links", size: .tile, action: actions.pasteLinks)
            } else {
                NabButton("Copy all", combo: key(.copySession), size: .tile, action: actions.copyAll)
                    .disabled(!ready)
                if assistant.needsProviderChoice {
                    // No AI to ask yet: the same button opens the chooser.
                    NabButton(RackText.askButton(needsSetup: true), combo: key(.summarize), kind: .primary, size: .tile)
                    {
                        actions.summarize(center.sessionSummaryIDs())
                    }
                    .disabled(!ready)
                } else {
                    NabButton(
                        RackText.askButton(needsSetup: false), combo: key(.summarize), kind: .primary, size: .tile
                    ) {
                        actions.ask(center.sessionSummaryIDs())
                    }
                    .disabled(!ready)
                }
                NabButton("End session", combo: key(.newSession), size: .tile, action: actions.newSession)
            }
        }
    }

    private func menu(sessionEmpty: Bool) -> some View {
        VStack(spacing: 0) {
            if !sessionEmpty {
                MenuRow(
                    label: "Nab the tab in front",
                    trailing: ShortcutStore.shared.isActive(.nab) ? nil : "no shortcut",
                    combo: ShortcutStore.shared.isActive(.nab) ? ShortcutStore.shared.combo(for: .nab) : nil,
                    action: actions.nabFrontTab)
                MenuRow(label: "Paste links", action: actions.pasteLinks)
            }
            Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, Space.s).padding(.vertical, 4)
            MenuRow(label: "Open Library") { actions.openLibrary(nil) }
            MenuRow(label: "Settings…", trailing: "⌘,", action: actions.openSettings)
        }
        .padding(.vertical, PanelMetrics.menuPadding)
    }
}

/// The cell above the session: the newest chats, those being written or not yet seen first.
private struct AnswersCell: View {
    let answers: [PanelAnswer]
    /// The row the arrow keys picked, counted in this cell.
    let keyed: Int?
    let actions: StatusController.Actions

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.headerGap) {
            HStack(spacing: Space.s) {
                Text("Answers").font(Typeface.rowTitle).foregroundStyle(Palette.ink)
                Spacer(minLength: Space.s)
                Button(action: actions.openAnswers) {
                    Text("All ›").font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("All answers")
            }
            .padding(.horizontal, 2)
            .frame(height: PanelMetrics.headerHeight)
            VStack(spacing: 0) {
                ForEach(Array(answers.enumerated()), id: \.element.id) { index, answer in
                    AnswerRow(answer: answer, number: index + 1, keyed: keyed == index) {
                        actions.openChat(answer.entryIDs)
                    }
                }
            }
        }
        .padding(PanelMetrics.cellPadding)
        .animation(Motion.settle, value: answers.map(\.id))
    }
}

private struct AnswerRow: View {
    let answer: PanelAnswer
    /// 1-based position; ⌘ and this number open the row while the panel is open.
    let number: Int
    /// Picked with the arrow keys: drawn as if hovered.
    let keyed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PreviewThumbs(covers: answer.covers)
                VStack(alignment: .leading, spacing: 2) {
                    Text(answer.title)
                        .font(Typeface.button)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    // The name gives way; "+N" and when stay whole.
                    HStack(spacing: 0) {
                        Text(answer.subtitle.head).truncationMode(.tail)
                        Text(answer.subtitle.tail).fixedSize()
                    }
                    .font(Typeface.meta)
                    .foregroundStyle(answer.phase == .failed ? Palette.error : Palette.inkTertiary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                marker.frame(width: PanelMetrics.markerWidth)
                KeyCapGroup(["⌘", "\(number)"])
                    .opacity(PanelMetrics.hintOpacity)
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)
            .frame(height: PanelMetrics.rowHeight)
            .background(
                hovering || keyed ? Palette.hover : .clear, in: .rect(cornerRadius: Radius.row, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help(answer.title)
        .accessibilityLabel("\(answer.title), \(answer.subtitle.text)")
        .accessibilityHint("Opens the chat")
    }

    @ViewBuilder private var marker: some View {
        switch answer.phase {
        case .writing: LimeSpinner(size: 10)
        case .unseen: Circle().fill(Palette.accent).frame(width: PanelMetrics.dotSize, height: PanelMetrics.dotSize)
        case .failed: Image(systemName: "exclamationmark").font(Typeface.iconMicro).foregroundStyle(Palette.error)
        case .read: EmptyView()
        }
    }
}

private struct SessionCell: View {
    let center: CaptureCenter
    let assistant: Assistant
    let tray: [Entry]
    /// The row the arrow keys picked, counted in this cell (negative while it is in the Answers cell).
    let keyed: Int?
    let actions: StatusController.Actions

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.headerGap) {
            header
                .frame(height: PanelMetrics.headerHeight)
            Group {
                if tray.isEmpty {
                    empty
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(tray.prefix(PanelLayout.visibleTrayRows).enumerated()), id: \.element.id) {
                            index, entry in
                            TrayRow(
                                entry: entry, onClipboard: entry.id == clipboardID, center: center,
                                hasChat: assistant.conversation([entry.id])?.messages.isEmpty == false,
                                keyed: keyed == index, actions: actions
                            ) {
                                actions.openLibrary(entry.id)
                            }
                            .transition(.rise)
                        }
                        let hidden = PanelLayout.hiddenTrayRows(tray.count)
                        if hidden > 0 {
                            Button(action: actions.openSession) {
                                Text("+\(hidden) more")
                                    .font(Typeface.meta)
                                    .foregroundStyle(Palette.inkSecondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                    .padding(.horizontal, 2)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .frame(height: PanelMetrics.moreHeight)
                            .accessibilityLabel("\(hidden) more in this session")
                        }
                    }
                }
            }
            .frame(height: PanelMetrics.listHeight(rows: tray.count), alignment: .top)
        }
        .padding(PanelMetrics.cellPadding)
        .frameProbe("tray.insert", Double(tray.count))
        .animation(Motion.settle, value: tray.map(\.id))
    }

    /// The entry whose context the auto-copy last put on the clipboard: the newest of those it copied.
    private var clipboardID: String? {
        tray.first { center.copiedIDs.contains($0.id) && $0.canShowClipboardMark }?.id
    }

    /// Work is going on: a capture is being read or an answer is being written.
    private var working: Bool { center.inFlight > 0 || !assistant.streaming.isEmpty }

    private var header: some View {
        HStack(spacing: Space.s) {
            // Filled while work goes on, a ring otherwise (U-6).
            Circle()
                .fill(working ? Palette.accent : .clear)
                .overlay(Circle().strokeBorder(working ? .clear : Palette.accentInk, lineWidth: 1.5))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text("This session").font(Typeface.rowTitle).foregroundStyle(Palette.ink)
            if !tray.isEmpty {
                Text(RackText.count(Tally(tray)))
                    .font(Typeface.meta)
                    .foregroundStyle(Palette.inkTertiary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: Space.s)
            if let start = tray.map(\.addedAt).min() {
                Text("since \(start.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()))")
                    .font(Typeface.meta)
                    .foregroundStyle(Palette.inkTertiary)
            }
            if !tray.isEmpty { more }
        }
        .padding(.horizontal, 2)
    }

    /// The ⋯ menu of the session (T3.2).
    private var more: some View {
        Menu {
            Button("Export session…", action: actions.exportTray).disabled(center.trayCaptures.isEmpty)
            Button("End session", action: actions.newSession)
        } label: {
            Image(systemName: "ellipsis").font(Typeface.iconSmall).foregroundStyle(Palette.inkSecondary)
                .frame(width: 22, height: PanelMetrics.headerHeight)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Session actions")
    }

    private var empty: some View {
        let shortcuts = ShortcutStore.shared
        let name = shortcuts.text(for: .nab) ?? "the shortcut"
        return Text(
            shortcuts.isActive(.nab)
                ? "Press \(name) with a page Nab reads in front, and it lands here."
                : shortcuts.combo(for: .nab) == nil
                    ? "Nab the tab from the list below, or set a shortcut in Settings."
                    : "Nab the tab from the list below; \(name) is in use by another app."
        )
        .font(Typeface.meta)
        .foregroundStyle(Palette.inkTertiary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
    }
}

private struct TrayRow: View {
    let entry: Entry
    let onClipboard: Bool
    let center: CaptureCenter
    let hasChat: Bool
    /// Picked with the arrow keys: drawn as if hovered.
    let keyed: Bool
    let actions: StatusController.Actions
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Thumbnail(entry: entry, width: 56, radius: Radius.chip)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(Typeface.button)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .help(entry.title)
                    status.contentTransition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)
            .frame(height: PanelMetrics.rowHeight)
            .background(
                hovering || keyed ? Palette.hover : .clear, in: .rect(cornerRadius: Radius.row, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .animation(Motion.snap, value: entry.phase)
        .dragSource(entry, onMissing: center.noteMissing)
        .accessibilityLabel("\(entry.title), \(statusText)")
        .accessibilityHint("Opens it in the library")
        .contextMenu {
            if entry.phase == .failed { Button("Try Again") { center.retry(entry.id) } }
            Button("Open on \(entry.source.displayName)") {
                // Only YouTube has a tab to bring forward; any other source opens its page.
                if YouTubeID.id(fromEntryID: entry.id) != nil {
                    PlaybackRouter.shared.openInBrowser(entryID: entry.id)
                } else {
                    NSWorkspace.shared.open(entry.url)
                }
            }
            Button("Copy Link") { Pasteboard.copy(entry.url.absoluteString) }
            if entry.capture != nil {
                Button(hasChat ? "Open chat" : "Summarize") { actions.summarize([entry.id]) }
                Button("Copy") { center.copy([entry]) }
            }
            Divider()
            Button("Remove from Session") { center.removeFromTray(entry.id) }
        }
    }

    private var statusText: String {
        switch entry.phase {
        case .fetching: "Fetching…"
        case .saving: entry.cardLine(saving: center.savingProgress[entry.id]) ?? "Saving…"
        case .failed: entry.failure ?? "Failed"
        case .ready: onClipboard && entry.canShowClipboardMark ? "On clipboard" : entry.cardLine() ?? entry.detailLine
        }
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 5) {
            switch entry.phase {
            case .fetching, .saving:
                LimeSpinner(size: 9)
                Text(statusText).foregroundStyle(Palette.inkSecondary)
            case .failed:
                Text(statusText).foregroundStyle(Palette.error)
            case .ready:
                if onClipboard && entry.canShowClipboardMark {
                    Image(systemName: "checkmark").font(Typeface.iconMicro).foregroundStyle(Palette.accentInk)
                    Text(statusText).foregroundStyle(Palette.ink)
                } else {
                    Text(statusText).foregroundStyle(Palette.inkTertiary)
                }
            }
        }
        .font(Typeface.meta)
        .lineLimit(1)
    }
}

/// A small spinner: a soft track with a lime arc turning on it. Still when Reduce Motion is on.
struct LimeSpinner: View {
    var size: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let angle =
                reduceMotion
                ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360
            ZStack {
                Circle().stroke(Palette.accentSoft, lineWidth: 1.5)
                Circle().trim(from: 0, to: 0.25).stroke(
                    Palette.accentInk, style: .init(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(angle - 90))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A line of the list under the buttons: label, optional shortcut or chevron, hover fill.
private struct MenuRow: View {
    let label: String
    var trailing: String?
    var combo: KeyCombo?
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(label).font(Typeface.body).foregroundStyle(Palette.ink)
                Spacer(minLength: Space.s)
                if let trailing {
                    Text(trailing).font(Typeface.mono).foregroundStyle(Palette.inkTertiary)
                }
                KeyCaps(combo)
            }
            .padding(.horizontal, 10)
            .frame(height: PanelMetrics.menuRowHeight)
            .background(
                hovering && enabled ? Palette.hover : .clear,
                in: .rect(cornerRadius: Radius.listRow, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
    }
}

extension Entry {
    /// "Turkish · ~13k tokens": the line under a finished video in the panel and the rack.
    var detailLine: String {
        guard let capture else { return "" }
        return RackText.detail(
            language: capture.transcript?.languageName,
            tokens: capture.transcript == nil ? nil : TokenEstimates.shared.tokens(for: capture))
    }
}
