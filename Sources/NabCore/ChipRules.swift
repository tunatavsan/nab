import Foundation

/// Where a timecode chip is in its interaction (T6). The order of precedence is `ChipRules.state`.
public enum ChipState: String, Sendable, CaseIterable {
    case rest, hover, pressed, active
}

/// A chip's fill, named by token; the app maps each to a palette color.
public enum ChipFill: Sendable, Equatable {
    case wash, soft, accent, accentPressed
}

public enum ChipInk: Sendable, Equatable {
    case accentInk, onAccent
}

/// The mark ahead of the time: a play triangle, or two bars while the moment is open.
public enum ChipGlyph: Sendable, Equatable {
    case play, playing
}

/// What a chip looks like in one state: the whole state → look table, free of any drawing.
public struct ChipLook: Equatable, Sendable {
    public var fill: ChipFill
    public var ink: ChipInk
    /// A 1 pt inner line in the accent at 40 %.
    public var inset: Bool
    public var glyph: ChipGlyph
    public var glyphOpacity: Double
    public var scale: Double
    /// Points the chip rises.
    public var lift: Double
    public var focusRing: Bool
}

public enum ChipRules {
    /// A pressed chip wins over everything, an open one over hover.
    public static func state(hovered: Bool, pressed: Bool, active: Bool) -> ChipState {
        if pressed { return .pressed }
        if active { return .active }
        return hovered ? .hover : .rest
    }

    /// With Reduce Motion on there is no rise and no growth; only the colors change.
    public static func look(_ state: ChipState, focused: Bool = false, reduceMotion: Bool = false) -> ChipLook {
        var look: ChipLook
        switch state {
        case .rest:
            look = ChipLook(
                fill: .wash, ink: .accentInk, inset: false, glyph: .play, glyphOpacity: 0.6, scale: 1, lift: 0,
                focusRing: false)
        case .hover:
            look = ChipLook(
                fill: .soft, ink: .accentInk, inset: true, glyph: .play, glyphOpacity: 1, scale: 1.04, lift: 1,
                focusRing: false)
        case .pressed:
            look = ChipLook(
                fill: .accentPressed, ink: .onAccent, inset: false, glyph: .play, glyphOpacity: 1, scale: 0.97,
                lift: 0, focusRing: false)
        case .active:
            look = ChipLook(
                fill: .accent, ink: .onAccent, inset: false, glyph: .playing, glyphOpacity: 1, scale: 1, lift: 0,
                focusRing: false)
        }
        look.focusRing = focused
        if reduceMotion {
            look.scale = 1
            look.lift = 0
        }
        return look
    }

    /// The chip's text: its spaces never break, so a chip stays on one line.
    public static func label(_ raw: String) -> String {
        raw.replacing(" ", with: "\u{00A0}")
    }

    /// What VoiceOver says: "Play from 12 minutes 40 seconds", with ", source 2" in a chat of several videos.
    public static func accessibilityLabel(_ citation: Citation) -> String {
        var text = "Play from " + spoken(citation.seconds)
        if let video = citation.video { text += ", source \(video)" }
        return text
    }

    /// "1 hour 2 minutes 3 seconds"; zero parts are left out, a zero time is "0 seconds".
    public static func spoken(_ seconds: TimeInterval) -> String {
        let total = seconds.wholeSeconds
        let parts = [(total / 3600, "hour"), ((total % 3600) / 60, "minute"), (total % 60, "second")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.isEmpty ? "0 seconds" : parts.joined(separator: " ")
    }

    /// The hover tooltip: "Play from 12:40 · ⌘-click opens it in the library".
    public static func help(_ citation: Citation) -> String {
        "Play from \(Timecode.string(citation.seconds)) · ⌘-click opens it in the library"
    }

    /// The least a button chip's touch target measures on either side (U-22).
    public static let minTarget: Double = 28

    /// How far a chip's hit area reaches past its drawn face, on each side, to meet `minTarget`.
    public static func targetInset(face: Double) -> Double {
        max(0, (minTarget - face) / 2)
    }

    /// The tooltip of a chip that does not open the library: "Play from 12:40".
    public static func playHelp(_ seconds: TimeInterval) -> String {
        "Play from \(Timecode.string(seconds))"
    }
}
