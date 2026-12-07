import NabAI
import NabCore
import SwiftUI

/// What the library shows before anything is nabbed.
struct FirstRunView: View {
    let model: LibraryModel
    @State private var link = ""
    @FocusState private var focused: Bool
    /// The provider's CLI check; nil until it came back.
    @State private var cli: CLIState?

    private var center: CaptureCenter { model.center }
    private var settings: AISettings { model.assistant.settings }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                intro
                pasteField
                steps
                aiStatus
                Text("Nab lives in the menu bar. You can close this window.")
                    .font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
            }
            .frame(width: 640)
            .padding(.vertical, Space.l)
            .frame(maxWidth: .infinity, minHeight: 0)
        }
        .defaultScrollAnchor(.center)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var intro: some View {
        VStack(spacing: 14) {
            AppMark()
            Text("Nab a link to start").font(Typeface.largeTitle).tracking(Typeface.largeTitleTracking)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(
                "\(RackText.supportedSources(center.registry.names)) It turns what it finds into text an AI can read and puts it on your clipboard, ready to paste anywhere."
            )
            .font(Typeface.reading).lineSpacing(5).foregroundStyle(Palette.inkSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 500)
        }
    }

    private var pasteField: some View {
        HStack(spacing: 10) {
            TextField("Paste a \(sourceList) link", text: $link)
                .textFieldStyle(.plain)
                .font(Typeface.reading)
                .focused($focused)
                .onSubmit(nab)
                .accessibilityLabel("\(sourceList) link")
            NabButton("Nab", kind: .primary, size: .large, action: nab)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 18).padding(.trailing, 6)
        .frame(height: 52)
        .background(Palette.control, in: .rect(cornerRadius: Radius.welcome, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.welcome, style: .continuous)
                .strokeBorder(focused ? Palette.accent : Palette.controlBorder, lineWidth: focused ? 1.5 : 1)
        )
    }

    /// "YouTube or Pinterest", from the sources Nab reads.
    private var sourceList: String { RackText.list(center.registry.names, "or") }

    private func nab() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        center.add(linksIn: text)
        link = ""
    }

    private var steps: some View {
        HStack(alignment: .top, spacing: Space.m) {
            let shortcuts = ShortcutStore.shared
            if center.shortcutAvailable {
                step(
                    KeyCaps(shortcuts.combo(for: .nab)), "Nab the tab in front",
                    "Works from any app while a \(sourceList) page is in front.")
            } else {
                step(
                    KeyCaps(shortcuts.combo(for: .nab)),
                    "\(shortcuts.text(for: .nab) ?? "The shortcut") is in use by another app",
                    "Use Front Tab in the menu bar panel to nab the tab in front.")
            }
            step(KeycapRow(["⌘", "V"]), "Paste into any AI", "Claude, ChatGPT, a notes app. Nab already copied it.")
            step(
                KeyCaps(shortcuts.combo(for: .summarize)), "Or ask about it",
                "Opens a window on the page in front. Nothing is sent until you ask or press Summarize.")
        }
    }

    private func step(_ keys: some View, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            keys
            Text(title).font(Typeface.cardTitle).foregroundStyle(Palette.ink)
            Text(text).font(Typeface.meta).lineSpacing(3).foregroundStyle(Palette.inkTertiary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
        .padding(Space.l)
        .background(Palette.raised.opacity(0.7), in: .rect(cornerRadius: Radius.welcome, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.welcome, style: .continuous).strokeBorder(Palette.line))
        .accessibilityElement(children: .combine)
    }

    private var aiStatus: some View {
        let line = startLine
        return HStack(spacing: 10) {
            Image(systemName: "sparkle").font(Typeface.iconBadge)
                .foregroundStyle(line.isReady ? Palette.accentInk : Palette.inkTertiary)
                .accessibilityHidden(true)
            Group {
                if case .ready(let provider, let name) = line {
                    HStack(spacing: 0) {
                        Text("AI ready · ").foregroundStyle(Palette.inkSecondary)
                        Text(provider).foregroundStyle(Palette.ink)
                        if !name.isEmpty {
                            Text(" · \(ModelNames.display(name))").foregroundStyle(Palette.inkSecondary)
                        }
                    }
                } else {
                    Text(line.text).foregroundStyle(Palette.inkSecondary)
                }
            }
            .font(Typeface.button.weight(.regular))
            .lineLimit(1)
            .onChange(of: line, initial: true) { _, now in UIProbe.state("firstrun ai", "=\(now.text)") }
            Spacer(minLength: 0)
            NabButton(line == .choose ? "Choose" : "Change", kind: .ghost) { model.go(.settings) }
                .help("Choose the AI model in Settings")
        }
        .padding(.leading, Space.l).padding(.trailing, 6)
        .frame(height: 48)
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line))
        .task(id: cliID) { await checkCLI() }
    }

    /// What the line says: saved choice and the CLI's own checks decide it, not the default settings (S-16).
    private var startLine: AIStartLine {
        AIStartLine.make(
            saved: AISettings.isSaved, settings: settings,
            problem: model.assistant.client.problem, cli: cli)
    }

    private var cliID: String { "\(settings.kind.rawValue)|\(settings.commands[settings.kind] ?? "")" }

    private func checkCLI() async {
        cli = nil
        guard settings.kind.isCLI else { return }
        let result = await CLIStatus.check(settings.kind, command: settings.commands[settings.kind])
        guard !Task.isCancelled else { return }
        cli = result
    }
}

/// The Nab mark on a dark tile.
struct AppMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.mark, style: .continuous).fill(
                Palette.markGround)
            RoundedRectangle(cornerRadius: Radius.mark, style: .continuous).strokeBorder(Palette.lineStrong)
            ZStack {
                QuoteMark(part: .left).fill(Palette.accent)
                QuoteMark(part: .right).fill(Palette.markQuote)
            }
            .frame(width: 54, height: 54)
        }
        .frame(width: 88, height: 88)
        .accessibilityLabel("Nab")
    }
}
