import NabCore
import SwiftUI

/// The block structure chat answers actually use: headings, paragraphs, lists, quotes, code.
enum MarkdownBlock: Hashable {
    case heading(String)
    case paragraph(String)
    case item(marker: String, text: String, level: Int)
    case quote(String)
    case code(String)
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?

        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            if trimmed.hasPrefix("```") {
                flush()
                code = []
            } else if trimmed.isEmpty {
                flush()
            } else if let m = trimmed.wholeMatch(of: /#{1,6}\s+(.+)/) {
                flush()
                blocks.append(.heading(String(m.1)))
            } else if trimmed.wholeMatch(of: /(?:-{3,}|\*{3,}|_{3,})/) != nil {
                flush()
                blocks.append(.rule)
            } else if let m = trimmed.wholeMatch(of: /[-*+•]\s+(.*)/) {
                flush()
                blocks.append(.item(marker: "•", text: String(m.1), level: level(indent)))
            } else if let m = trimmed.wholeMatch(of: /(\d{1,3})[.)]\s+(.*)/) {
                flush()
                blocks.append(.item(marker: "\(m.1).", text: String(m.2), level: level(indent)))
            } else if let m = trimmed.wholeMatch(of: />\s?(.*)/) {
                flush()
                if case .quote(let previous)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(previous + "\n" + m.1)
                } else {
                    blocks.append(.quote(String(m.1)))
                }
            } else if paragraph.isEmpty, indent > 0, case .item(let marker, let text, let level)? = blocks.last {
                // A wrapped list item.
                blocks[blocks.count - 1] = .item(marker: marker, text: text + " " + trimmed, level: level)
            } else {
                paragraph.append(trimmed)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    private static func level(_ indent: Int) -> Int { indent < 2 ? 0 : indent < 6 ? 1 : 2 }
}

/// One paragraph's inline content: text runs with the timecode chips between them.
@MainActor
struct InlineContent {
    enum Piece {
        case text(AttributedString)
        case chip(ChipSpec)
    }

    var pieces: [Piece]
    var chips: [ChipSpec] { pieces.compactMap { if case .chip(let chip) = $0 { chip } else { nil } } }

    init(plain: AttributedString) { pieces = [.text(plain)] }
    init(pieces: [Piece]) { self.pieces = pieces }

    /// The text without chips, for blocks that have none.
    var plain: AttributedString {
        pieces.reduce(into: AttributedString()) { if case .text(let text) = $1 { $0 += text } }
    }

    /// Glyphs in reading order, for the reveal edge.
    var length: Int {
        pieces.reduce(0) {
            switch $1 {
            case .text(let text): $0 + text.characters.count
            case .chip(let chip): $0 + chip.label.count + 2
            }
        }
    }

    /// The paragraph as one `Text`. A chip's time is its own piece, marked with its number and padded by
    /// no-break spaces, kerned to reserve room for the box and its glyph, and it keeps the link.
    func text(ink: (ChipSpec) -> Color) -> Text {
        guard !chips.isEmpty else { return Text(plain) }
        var interpolation = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: pieces.count)
        for piece in pieces {
            switch piece {
            case .text(let text): interpolation.appendInterpolation(Text(text))
            case .chip(let chip):
                var run = AttributedString("\u{00A0}" + chip.label + "\u{00A0}")
                run.swiftUI.font = Typeface.chip
                run.swiftUI.foregroundColor = ink(chip)
                run.link = chip.citation.url
                let first = run.startIndex..<run.characters.index(after: run.startIndex)
                let last = run.characters.index(before: run.endIndex)..<run.endIndex
                run[first].swiftUI.kern = ChipMetrics.leadingKern
                run[last].swiftUI.kern = ChipMetrics.trailingKern
                interpolation.appendInterpolation(Text(run).customAttribute(ChipMark(index: chip.index)))
            }
        }
        return Text(LocalizedStringKey(stringInterpolation: interpolation))
    }
}

/// A parsed answer: blocks with their inline styling done once, and where each starts in reading
/// order, so a reveal edge can run across all of them.
@MainActor
struct MarkdownDocument {
    struct Block {
        let kind: MarkdownBlock
        let content: InlineContent
        let offset: Int
    }

    let blocks: [Block]
    let length: Int

    init(_ source: String) {
        var blocks: [Block] = []
        var offset = 0
        var chips = 0
        for kind in MarkdownBlock.parse(source) {
            let content: InlineContent
            switch kind {
            case .heading(let raw), .paragraph(let raw), .quote(let raw), .item(_, let raw, _):
                content = MarkdownText.styled(raw, strong: Typeface.chatStrong, firstChip: chips + 1)
                chips += content.chips.count
            case .code(let raw): content = InlineContent(plain: AttributedString(raw))
            case .rule: content = InlineContent(plain: AttributedString(" "))
            }
            blocks.append(Block(kind: kind, content: content, offset: offset))
            // A list marker is one glyph ahead of its item.
            offset += content.length + (kind.isItem ? 1 : 0)
        }
        self.blocks = blocks
        length = offset
    }
}

extension MarkdownBlock {
    fileprivate var isItem: Bool { if case .item = self { true } else { false } }
}

/// Renders an answer. Timecodes become chips the chat handles through `openURL`; the one that matches `active`
/// (the passage open in the transcript drawer) is filled. With a clock, the text writes itself in at the
/// display's rate; without one it is drawn as is.
struct MarkdownText: View {
    let source: String
    var clock: RevealClock?
    var active: Citation?
    @State private var tracker = ChipTracker()

    var body: some View {
        Group {
            if let clock {
                // Selectable text is drawn by AppKit and skips custom renderers, so selection waits
                // until the answer has written itself in. A half-streamed answer also closes its
                // open bold and code spans instead of showing raw markers.
                let document = MarkdownDocument(Self.closingOpenSpans(source))
                TimelineView(.animation) { context in
                    blocks(document, head: clock.head(at: context.date, length: document.length))
                }
            } else {
                blocks(MarkdownDocument(source), head: nil)
                    .textSelection(.enabled)
            }
        }
        .tint(Palette.accentInk)
    }

    static func closingOpenSpans(_ text: String) -> String {
        guard let lastLine = text.split(separator: "\n", omittingEmptySubsequences: false).last else { return text }
        var closed = text
        if lastLine.components(separatedBy: "**").count % 2 == 0 { closed += "**" }
        if lastLine.filter({ $0 == "`" }).count % 2 == 1 { closed += "`" }
        return closed
    }

    private func blocks(_ document: MarkdownDocument, head: Double?) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                view(for: block, head: head.map { $0 - Double(block.offset) })
            }
        }
    }

    @ViewBuilder private func view(for block: MarkdownDocument.Block, head: Double?) -> some View {
        switch block.kind {
        case .heading:
            inline(block.content, heading: true, head: head)
                .padding(.top, Space.xs)
        case .paragraph:
            inline(block.content, head: head)
        case .item(let marker, _, let level):
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(marker)
                    .font(marker == "•" ? Typeface.chat : Typeface.mono)
                    .foregroundStyle(Palette.inkTertiary)
                    .revealed(head)
                    .frame(minWidth: 12, alignment: .trailing)
                inline(block.content, head: head.map { $0 - 1 })
            }
            .padding(.leading, CGFloat(level) * 18)
        case .quote:
            inline(block.content, color: Palette.inkSecondary, head: head)
                .padding(.leading, Space.m)
                .overlay(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(width: 3).opacity(head.map { $0 > 0 ? 1 : 0 } ?? 1)
                }
        case .code:
            ScrollView(.horizontal) {
                Text(block.content.plain)
                    .font(Typeface.mono)
                    .foregroundStyle(Palette.ink)
                    .revealed(head)
                    .padding(Space.m)
            }
            .scrollIndicators(.never)
            .background(
                Palette.hover.opacity(head.map { $0 > 0 ? 1 : 0 } ?? 1),
                in: .rect(cornerRadius: Radius.row, style: .continuous))
        case .rule:
            Rectangle().fill(Palette.line).frame(height: 1).padding(.vertical, Space.xs)
                .opacity(head.map { min(max($0 / RevealMotion.window, 0), 1) } ?? 1)
        }
    }

    private func inline(
        _ content: InlineContent, heading: Bool = false, color: Color = Palette.ink, head: Double?
    ) -> some View {
        content.text { ink(of: $0) }
            .font(heading ? Typeface.chatStrong : Typeface.chat)
            .foregroundStyle(color)
            .revealed(head)
            .lineSpacing(Typeface.chatLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .chipBoxes(content.chips, head: head, tracker: tracker) { state(of: $0) }
    }

    private func state(of chip: ChipSpec) -> ChipState {
        tracker.state(of: chip, active: Self.isActive(chip.citation, active))
    }

    private func ink(of chip: ChipSpec) -> Color {
        ChipRules.look(state(of: chip)).ink.color
    }

    /// Inline Markdown with the type tokens applied: DM Sans has no synthesized bold, so strong runs
    /// get the semibold face explicitly. Timecode links become chips numbered from `firstChip`.
    static func styled(_ text: String, strong: Font, firstChip: Int = 1) -> InlineContent {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result =
            (try? AttributedString(markdown: Citation.link(text), options: options)) ?? AttributedString(text)
        let runs = result.runs.map { ($0.range, $0.link, $0.inlinePresentationIntent) }
        var chips: [(Range<AttributedString.Index>, Citation, String)] = []
        for (range, link, intent) in runs {
            if link?.scheme == Citation.scheme {
                if let citation = link.flatMap(Citation.init(url:)) {
                    chips.append((range, citation, ChipRules.label(String(result[range].characters))))
                }
            } else if let intent {
                if intent.contains(.code) {
                    result[range].swiftUI.font = Typeface.mono
                    result[range].swiftUI.backgroundColor = Palette.hover
                } else if intent.contains(.stronglyEmphasized) {
                    result[range].swiftUI.font = strong
                }
            }
        }
        var pieces: [InlineContent.Piece] = []
        var from = result.startIndex
        for (offset, chip) in chips.enumerated() {
            pieces.append(.text(AttributedString(result[from..<chip.0.lowerBound])))
            pieces.append(.chip(ChipSpec(index: firstChip + offset, citation: chip.1, label: chip.2)))
            from = chip.0.upperBound
        }
        pieces.append(.text(AttributedString(result[from..<result.endIndex])))
        return InlineContent(pieces: pieces)
    }
}

extension MarkdownText {
    /// Whether a citation points at the moment that is open in the drawer. A chat of one video leaves the video out.
    static func isActive(_ citation: Citation, _ active: Citation?) -> Bool {
        guard let active else { return false }
        return (citation.video ?? 1) == (active.video ?? 1) && citation.seconds == active.seconds
    }
}

extension Text {
    /// Applies the reveal when an edge is given.
    @ViewBuilder fileprivate func revealed(_ head: Double?) -> some View {
        if let head { textRenderer(RevealRenderer(head: head)) } else { self }
    }
}
