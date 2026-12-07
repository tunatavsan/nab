import AppKit
import NabAI
import NabCore
import SwiftUI

/// The settings page: one centered column of sections, in the manner of System Settings.
struct SettingsView: View {
    @Bindable var assistant: Assistant
    let shortcutAvailable: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Settings")
                    .font(Typeface.largeTitle)
                    .tracking(Typeface.largeTitleTracking)
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                SettingsAICard(assistant: assistant)
                SettingsPromptsSection(assistant: assistant)
                SettingsCaptureSection()
                SettingsDownloadsSection()
                SettingsGeneralSection()
                SettingsShortcutsSection()
            }
            .frame(width: 680, alignment: .leading)
            .padding(.vertical, Space.xl)
            .frame(maxWidth: .infinity)
        }
        // Every group is long text; the page is one reading cell and the groups are raised cards inside it.
        .libraryCell(reading: true)
    }
}

// MARK: Capture

private struct SettingsCaptureSection: View {
    @AppStorage("autoCopy") private var autoCopy = true
    @AppStorage("sessionIdleMinutes") private var idleMinutes = 5

    var body: some View {
        SettingsSection(title: "Capture", footnote: "Dubbed videos use the captions of the language you hear.") {
            SettingsGroup {
                SettingsToggleRow(
                    title: "Copy each item when it lands", detail: "Videos as context, photos and clips as files.",
                    isOn: $autoCopy)
                SettingsRow(title: "New session after", detail: "Items nabbed close together join one session.") {
                    ValueStepper(value: $idleMinutes, range: 1...60) { "\($0) min" }
                }
                SettingsRow(title: "Library folder", detail: "Your library and chats are stored here.") {
                    NabButton("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            LibraryStore.defaultFolder.deletingLastPathComponent()
                        ])
                    }
                }
            }
        }
    }
}

// MARK: Prompts

private struct SettingsPromptsSection: View {
    @Bindable var assistant: Assistant
    @State private var editing: Prompt?
    @State private var summaryUndo: UndoOffer<String>?
    @State private var systemUndo: UndoOffer<String>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Prompt: String, Equatable {
        case summary, system
    }

    private func text(_ prompt: Prompt) -> Binding<String> {
        switch prompt {
        case .summary: $assistant.settings.summaryPrompt
        case .system: $assistant.settings.systemPrompt
        }
    }

    private func undo(_ prompt: Prompt) -> Binding<UndoOffer<String>?> {
        prompt == .summary ? $summaryUndo : $systemUndo
    }

    var body: some View {
        SettingsSection(title: "Prompts") {
            SettingsGroup {
                promptRow(
                    .summary, title: "Summary prompt", detail: "Sent when you press Summarize.",
                    edited: assistant.settings.summaryPrompt != AISettings.defaultSummaryPrompt)
                if editing == .summary {
                    PromptEditor(
                        title: "Summary prompt", text: text(.summary),
                        original: AISettings.defaultSummaryPrompt, undo: undo(.summary),
                        note: "Sent when you press Summarize. {language} becomes the language you answer in.")
                }
                promptRow(
                    .system, title: "System prompt", detail: "How the assistant behaves in every chat.",
                    edited: assistant.settings.systemPrompt != AISettings.defaultSystemPrompt)
                if editing == .system {
                    PromptEditor(
                        title: "System prompt", text: text(.system),
                        original: AISettings.defaultSystemPrompt, undo: undo(.system),
                        note: "How the assistant behaves in every chat. {language} becomes the language you answer in.")
                }
            }
        }
        .undoExpires($summaryUndo)
        .undoExpires($systemUndo)
        .task { await drive() }
    }

    /// Debug builds only: `NAB_SETTINGS_DRIVE=<action>:<prompt>@<seconds>,…` (`edit`, `type`, `reset`, `undo`) acts on
    /// a prompt through the same code a click runs, for runs that have no way to click. `type` appends text to it.
    private func drive() async {
        #if DEBUG
            guard let raw = ProcessInfo.processInfo.environment["NAB_SETTINGS_DRIVE"] else { return }
            var elapsed = 0.0
            for item in raw.split(separator: ",") {
                let parts = item.split(whereSeparator: { ":@".contains($0) })
                guard parts.count == 3, let prompt = Prompt(rawValue: String(parts[1])), let at = Double(parts[2])
                else { continue }
                try? await Task.sleep(for: .seconds(max(0, at - elapsed)))
                elapsed = max(elapsed, at)
                guard !Task.isCancelled else { return }
                switch parts[0] {
                case "edit": editing = prompt
                case "type": text(prompt).wrappedValue += " (edited)"
                case "reset":
                    let original = prompt == .summary ? AISettings.defaultSummaryPrompt : AISettings.defaultSystemPrompt
                    PromptEditor.reset(text(prompt), to: original, undo: undo(prompt))
                case "undo": PromptEditor.undo(text(prompt), undo: undo(prompt))
                default: break
                }
            }
        #endif
    }

    private func promptRow(_ prompt: Prompt, title: String, detail: String, edited: Bool) -> some View {
        SettingsRow(title: title, detail: edited ? "\(detail) Edited." : detail) {
            NabButton(editing == prompt ? "Done" : "Edit") {
                withAnimation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion)) {
                    editing = editing == prompt ? nil : prompt
                }
            }
            .accessibilityLabel(editing == prompt ? "Done editing \(title)" : "Edit \(title)")
        }
    }
}

private struct PromptEditor: View {
    let title: String
    @Binding var text: String
    let original: String
    @Binding var undo: UndoOffer<String>?
    let note: String
    @FocusState private var focused: Bool

    /// Puts the default back and keeps what was there for `UndoOffer.window` seconds.
    static func reset(_ text: Binding<String>, to original: String, undo: Binding<UndoOffer<String>?>) {
        guard text.wrappedValue != original else { return }
        undo.wrappedValue = UndoOffer(previous: text.wrappedValue)
        text.wrappedValue = original
        UIProbe.log("settings prompt reset undo=on")
    }

    static func undo(_ text: Binding<String>, undo: Binding<UndoOffer<String>?>) {
        guard let offer = undo.wrappedValue else { return }
        text.wrappedValue = offer.previous
        undo.wrappedValue = nil
        UIProbe.log("settings prompt undo length=\(offer.previous.count)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(Typeface.label).foregroundStyle(Palette.inkTertiary)
                Spacer()
                if undo != nil {
                    NabButton("Undo", kind: .ghost) { Self.undo($text, undo: $undo) }
                } else if text != original {
                    NabButton("Reset", kind: .ghost) { Self.reset($text, to: original, undo: $undo) }
                }
            }
            TextEditor(text: $text)
                .font(Typeface.code)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 130)
                .focused($focused)
                .background(Palette.field, in: .rect(cornerRadius: Radius.row, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.line))
                .accessibilityLabel(title)
            Text(note).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
        }
        .settingsRowFrame()
        // "Edit" opens the editor with the cursor in it (S-21).
        .task { focused = true }
    }
}
