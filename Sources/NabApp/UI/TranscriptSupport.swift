import NabCore
import SwiftUI

/// Paragraphs of a transcript are grouped once per capture; a four-hour video has thousands of segments.
@MainActor
enum TranscriptCache {
    private static var store: [String: (key: Int, paragraphs: [Paragraph])] = [:]

    /// `window` is the passage length in seconds: 45 for reading, shorter for the drawer.
    static func paragraphs(of capture: Capture, id: String, window: TimeInterval = 45) -> [Paragraph] {
        guard let transcript = capture.transcript else { return [] }
        let key = transcript.segments.count &* 31 &+ capture.chapters.count
        let slot = "\(id)@\(Int(window))"
        if let hit = store[slot], hit.key == key { return hit.paragraphs }
        let paragraphs = transcript.paragraphs(chapters: capture.chapters, window: window)
        store[slot] = (key, paragraphs)
        return paragraphs
    }
}

enum TranscriptText {
    /// A paragraph with its find hits marked: washed, and the current one filled.
    @MainActor
    static func marked(
        _ text: String, matches: [(index: Int, match: TranscriptMatch)], current: Int?
    ) -> AttributedString {
        var result = AttributedString(text)
        let count = result.characters.count
        for (index, match) in matches where match.offset + match.length <= count {
            let start = result.characters.index(result.startIndex, offsetBy: match.offset)
            let end = result.characters.index(start, offsetBy: match.length)
            let on = index == current
            result[start..<end].backgroundColor = on ? Palette.accent : Palette.accentWash
            result[start..<end].foregroundColor = on ? Palette.onAccent : Palette.accentInk
        }
        return result
    }

    /// The whole transcript as plain text, one timecoded passage per paragraph.
    static func plain(_ paragraphs: [Paragraph]) -> String {
        paragraphs.map { "\(Timecode.string($0.start))  \($0.text)" }.joined(separator: "\n\n")
    }
}

/// A small icon button for field adornments: `Space.minTarget` square, quiet until hovered.
struct FieldIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Typeface.iconSmall)
                .foregroundStyle(hovering ? Palette.ink : Palette.inkSecondary)
                .frame(width: Space.minTarget, height: Space.minTarget)
                .background(
                    hovering ? Palette.hover : .clear, in: .rect(cornerRadius: Radius.small, style: .continuous)
                )
                .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The one find field of a transcript, for the reading column and the chat's drawer: the same look, the same keys
/// (Return next, ⇧Return previous, Esc clears), the same counter and arrows. The owner keeps the hit that is current.
struct TranscriptFindField: View {
    @Binding var query: String
    var focus: FocusState<Bool>.Binding
    let search: TranscriptSearch
    let current: Int?
    /// A fixed width, or nil to fill the room given.
    var width: CGFloat?
    let step: (_ forward: Bool) -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "magnifyingglass").font(Typeface.iconSmall).foregroundStyle(Palette.inkSecondary)
            TextField("Find in transcript", text: $query)
                .textFieldStyle(.plain)
                .font(Typeface.body)
                .foregroundStyle(Palette.ink)
                .focused(focus)
                .onSubmit { step(true) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    step(false)
                    return .handled
                }
                .onKeyPress(.escape, phases: .down) { _ in
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
                .accessibilityLabel("Find in transcript")
            if search.isActive {
                Text(search.counterText(current: current))
                    .font(Typeface.meta).foregroundStyle(Palette.inkTertiary).lineLimit(1).fixedSize()
                HStack(spacing: 0) {
                    FieldIconButton(symbol: "chevron.up", help: "Previous match (⇧Return)") { step(false) }
                    FieldIconButton(symbol: "chevron.down", help: "Next match (Return)") { step(true) }
                }
                .disabled(search.matches.isEmpty)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        // 30 pt holds the 24 pt arrows with a 3 pt margin above and below.
        .frame(width: width, height: 30)
        .background(Palette.raised, in: .rect(cornerRadius: Radius.find, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.find, style: .continuous)
                .strokeBorder(
                    focus.wrappedValue ? Palette.accent : Palette.line, lineWidth: focus.wrappedValue ? 1.5 : 1)
        )
        .animation(Motion.snap, value: focus.wrappedValue)
    }
}
