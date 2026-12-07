import AppKit
import NabCore
import SwiftUI

// The timecode chip (T6): a rounded, padded, pressable box behind a time in an answer. The text keeps
// running inline and carries the link; the box is drawn behind it from the text's own layout, so it follows
// wrapping, selection and the reveal. States and their looks are `ChipRules` in NabCore.

enum ChipMetrics {
    /// Air between the box and the neighboring word.
    static let gap: CGFloat = 2
    static let padX: CGFloat = 6
    static let glyph: CGFloat = 7
    static let glyphGap: CGFloat = 3
    /// Space the text reserves ahead of the time (the box's edge, its padding and the glyph) and after it.
    static let leading = gap + padX + glyph + glyphGap
    static let trailing = padX + gap
    /// The chip face's no-break space: the reserved space is that character plus a kern making up the rest, because
    /// a zero-width character would take its kern with it.
    static let spaceWidth = NSString("\u{00A0}").size(
        withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)]
    ).width
    static let leadingKern = leading - spaceWidth
    static let trailingKern = trailing - spaceWidth
    /// The box reaches this far above and below the text's own box.
    static let padY: CGFloat = 1
    /// Colors only, with Reduce Motion on.
    static let reducedFade = 0.12
    /// The two bars of the open chip's glyph.
    static let barWidth: CGFloat = 2.5
    static let barGap: CGFloat = 2
    static let insetOpacity = 0.4
}

extension ChipFill {
    var color: Color {
        switch self {
        case .wash: Palette.accentWash
        case .soft: Palette.accentSoft
        case .accent: Palette.accent
        case .accentPressed: Palette.accent.opacity(0.6)
        }
    }
}

/// The chip's own text color. `Palette.accentInk` is 3.4:1 on the light wash over a gray window, so light
/// appearance uses a deeper green (4.5:1 or better on the rest and hover fills); dark is `Palette.accentInk`.
enum ChipPalette {
    static let ink = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0xC6 / 255, green: 0xF0 / 255, blue: 0x6A / 255, alpha: 1)
                : NSColor(srgbRed: 0x2A / 255, green: 0x44 / 255, blue: 0x08 / 255, alpha: 1)
        })
}

extension ChipInk {
    var color: Color { self == .accentInk ? ChipPalette.ink : Palette.onAccent }
}

/// Marks the text of one chip, so its box can be found in the text's layout.
struct ChipMark: TextAttribute {
    let index: Int
}

/// A chip of an answer: its number (1-based, in reading order) and the moment it opens.
struct ChipSpec: Hashable {
    let index: Int
    let citation: Citation
    let label: String
}

/// Which chip the pointer is over or pressing, shared by every paragraph of one answer.
@MainActor
@Observable
final class ChipTracker {
    var hovered: Int?
    var pressed: Int?

    func state(of chip: ChipSpec, active: Bool) -> ChipState {
        if let forced = ChipDriver.shared.forced[chip.index] { return forced }
        return ChipRules.state(hovered: hovered == chip.index, pressed: pressed == chip.index, active: active)
    }
}

/// Debug hook target: `NAB_OPEN=chip:hover:2` holds the second chip of every answer in that state
/// (`hover`, `press`, `active`; `rest` releases it, `clear` releases all).
@MainActor
@Observable
final class ChipDriver {
    static let shared = ChipDriver()
    var forced: [Int: ChipState] = [:]
    /// Holds every button chip (transcript, drawer, chapters) in a state: `chip:block:hover`, `…:press`, `…:active`.
    var blockForced: ChipState?

    func apply(_ event: String) {
        let parts = event.split(separator: ":").map(String.init)
        if parts == ["clear"] {
            forced = [:]
            return
        }
        if parts.count == 2, parts[0] == "block" {
            switch parts[1] {
            case "hover": blockForced = .hover
            case "press": blockForced = .pressed
            case "active": blockForced = .active
            case "rest": blockForced = nil
            default: UIProbe.log("hook unknown=chip:\(event)")
            }
            return
        }
        guard parts.count == 2, let index = Int(parts[1]) else {
            return UIProbe.log("hook unknown=chip:\(event)")
        }
        switch parts[0] {
        case "hover": forced[index] = .hover
        case "press": forced[index] = .pressed
        case "active": forced[index] = .active
        case "rest": forced[index] = nil
        default: UIProbe.log("hook unknown=chip:\(event)")
        }
    }
}

/// Where the chips sit inside one text, in that text's coordinates; the pointer is matched against it.
@MainActor
final class ChipHits {
    struct Box {
        let index: Int
        let rect: CGRect
    }
    var boxes: [Box] = []

    func chip(at point: CGPoint) -> Int? {
        boxes.first { $0.rect.contains(point) }?.index
    }
}

extension View {
    /// Draws the chips of `chips` behind this text and reacts to the pointer over them. `head` is the reveal edge
    /// in glyphs from the text's start: a box appears with its first glyph.
    func chipBoxes(
        _ chips: [ChipSpec], head: Double?, tracker: ChipTracker, state: @escaping (ChipSpec) -> ChipState
    ) -> some View {
        modifier(ChipBoxes(chips: chips, head: head, tracker: tracker, state: state))
    }
}

private struct ChipBoxes: ViewModifier {
    let chips: [ChipSpec]
    let head: Double?
    let tracker: ChipTracker
    let state: (ChipSpec) -> ChipState
    @State private var hits = ChipHits()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private struct Frame: Identifiable {
        let id: Int
        let spec: ChipSpec
        let rect: CGRect
        let start: Int
    }

    func body(content: Content) -> some View {
        content
            .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    let frames = frames(layouts, proxy)
                    let _ = remember(frames)
                    ZStack(alignment: .topLeading) {
                        ForEach(frames) { frame in
                            ChipBox(
                                rect: frame.rect, state: state(frame.spec), reduceMotion: reduceMotion,
                                reveal: reveal(frame.start), spec: frame.spec
                            ) { openURL(frame.spec.citation.url) }
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .onContinuousHover { phase in
                let hit: Int?
                switch phase {
                case .active(let point): hit = hits.chip(at: point)
                case .ended: hit = nil
                }
                if tracker.hovered != hit { tracker.hovered = hit }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let hit = hits.chip(at: drag.startLocation)
                        if tracker.pressed != hit { tracker.pressed = hit }
                    }
                    .onEnded { _ in tracker.pressed = nil }
            )
            .pointerStyle(chips.contains { $0.index == tracker.hovered } ? .link : nil)
            .help(chips.first { $0.index == tracker.hovered }.map { ChipRules.help($0.citation) } ?? "")
    }

    /// Keeps where the boxes are for the pointer.
    private func remember(_ frames: [Frame]) {
        hits.boxes = frames.map { ChipHits.Box(index: $0.spec.index, rect: $0.rect) }
    }

    private func reveal(_ start: Int) -> Double {
        guard let head else { return 1 }
        return min(max((head - Double(start)) / RevealMotion.window, 0), 1)
    }

    /// One box per chip per line, from the runs that carry the chip's mark.
    private func frames(_ layouts: [Text.LayoutKey.AnchoredLayout], _ proxy: GeometryProxy) -> [Frame] {
        var result: [Frame] = []
        for anchored in layouts {
            let origin = proxy[anchored.origin]
            var glyphs = 0
            for line in anchored.layout {
                var onLine: [Int: (CGRect, Int)] = [:]
                for run in line {
                    if let mark = run[ChipMark.self] {
                        let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                        if let existing = onLine[mark.index] {
                            onLine[mark.index] = (existing.0.union(rect), existing.1)
                        } else {
                            onLine[mark.index] = (rect, glyphs)
                        }
                    }
                    glyphs += run.count
                }
                for (index, found) in onLine.sorted(by: { $0.key < $1.key }) {
                    guard let spec = chips.first(where: { $0.index == index }) else { continue }
                    let box = found.0.insetBy(dx: ChipMetrics.gap, dy: -ChipMetrics.padY)
                    result.append(Frame(id: result.count, spec: spec, rect: box, start: found.1))
                }
            }
        }
        return result
    }
}

/// One chip's box and glyph, in its state's look.
private struct ChipBox: View {
    let rect: CGRect
    let state: ChipState
    let reduceMotion: Bool
    let reveal: Double
    let spec: ChipSpec
    let open: () -> Void

    var body: some View {
        let look = ChipRules.look(state, reduceMotion: reduceMotion)
        let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
        ZStack(alignment: .leading) {
            shape.fill(look.fill.color)
            if look.inset {
                shape.strokeBorder(Palette.accent.opacity(ChipMetrics.insetOpacity), lineWidth: 1)
            }
            glyph(look).padding(.leading, ChipMetrics.padX)
        }
        .frame(width: rect.width, height: rect.height)
        .scaleEffect(look.scale)
        .offset(y: -look.lift)
        .opacity(reveal)
        .animation(
            reduceMotion
                ? .easeOut(duration: ChipMetrics.reducedFade) : state == .active ? Motion.snap : Motion.press,
            value: look
        )
        .position(x: rect.midX, y: rect.midY)
        .onChange(of: state, initial: true) { old, new in
            if new != .rest || old != new { UIProbe.log("chip state=\(new.rawValue) n=\(spec.index)") }
        }
        .accessibilityElement()
        .accessibilityLabel(ChipRules.accessibilityLabel(spec.citation))
        .accessibilityAddTraits(.isLink)
        .accessibilityAction(.default, open)
    }

    private func glyph(_ look: ChipLook) -> some View { ChipGlyphView(look: look) }
}

/// The mark ahead of the time, in a look's ink and opacity.
struct ChipGlyphView: View {
    let look: ChipLook

    var body: some View {
        let color = look.ink.color.opacity(look.glyphOpacity)
        switch look.glyph {
        case .play:
            Triangle().fill(color).frame(width: ChipMetrics.glyph * 0.8, height: ChipMetrics.glyph)
        case .playing:
            HStack(spacing: ChipMetrics.barGap) {
                RoundedRectangle(cornerRadius: 1).frame(width: ChipMetrics.barWidth, height: ChipMetrics.glyph)
                RoundedRectangle(cornerRadius: 1).frame(width: ChipMetrics.barWidth, height: ChipMetrics.glyph)
            }
            .foregroundStyle(color)
            .frame(width: ChipMetrics.glyph * 0.8, alignment: .leading)
        }
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

extension ChipMetrics {
    /// A button chip's face: 3 pt above and below the 11.5 pt text.
    static let faceHeight: CGFloat = 20
    static let facePadY: CGFloat = 3
    /// Room for the longest label ("1:02:03") plus glyph and padding, so a column of chips lines up.
    static let blockColumn: CGFloat = 78
}

/// A button chip's look: the box, glyph and time in the state's look, with the focus ring when keyboard focus is on it.
struct ChipFace: View {
    let label: String
    let active: Bool
    let hot: Bool
    let pressed: Bool
    @State private var hovering = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: ChipState {
        if let forced = ChipDriver.shared.blockForced { return forced }
        return ChipRules.state(hovered: hovering || hot, pressed: pressed, active: active)
    }

    var body: some View {
        let look = ChipRules.look(state, focused: focused, reduceMotion: reduceMotion)
        let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
        let inset = CGFloat(ChipRules.targetInset(face: Double(ChipMetrics.faceHeight)))
        HStack(spacing: ChipMetrics.glyphGap) {
            ChipGlyphView(look: look)
            Text(label).font(Typeface.chip).foregroundStyle(look.ink.color)
        }
        .padding(.horizontal, ChipMetrics.padX)
        .padding(.vertical, ChipMetrics.facePadY)
        .background(shape.fill(look.fill.color))
        .overlay {
            if look.inset { shape.strokeBorder(Palette.accent.opacity(ChipMetrics.insetOpacity), lineWidth: 1) }
        }
        .overlay {
            if look.focusRing { shape.inset(by: -1).strokeBorder(Palette.accent, lineWidth: 2) }
        }
        .scaleEffect(look.scale)
        .offset(y: -look.lift)
        .animation(
            reduceMotion
                ? .easeOut(duration: ChipMetrics.reducedFade) : state == .active ? Motion.snap : Motion.press,
            value: look
        )
        // The touch target reaches 28 pt without moving the row's layout.
        .padding(.vertical, inset)
        .contentShape(.rect)
        .padding(.vertical, -inset)
        .onHover { hovering = $0 }
        .onChange(of: state, initial: true) { old, new in
            if new != .rest || old != new { UIProbe.log("chip state=\(new.rawValue) block=\(label)") }
        }
    }
}

struct ChipButtonStyle: ButtonStyle {
    let label: String
    let active: Bool
    let hot: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChipFace(label: label, active: active, hot: hot, pressed: configuration.isPressed)
            .focusEffectDisabled()
    }
}
