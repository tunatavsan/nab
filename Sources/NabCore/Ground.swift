import Foundation

/// A color in sRGB, each channel 0...255.
public struct RGB: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: UInt32) {
        self.init(Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF))
    }

    public static let white = RGB(255, 255, 255)
    public static let black = RGB(0, 0, 0)

    /// `self` drawn over `bottom` with `alpha` coverage, blended in sRGB values.
    public func over(_ bottom: RGB, alpha: Double) -> RGB {
        RGB(
            r * alpha + bottom.r * (1 - alpha), g * alpha + bottom.g * (1 - alpha),
            b * alpha + bottom.b * (1 - alpha))
    }

    /// Relative luminance (WCAG).
    public var luminance: Double {
        func linear(_ v: Double) -> Double {
            let s = v / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// CIE lightness, 0 (black) to 100 (white).
    public var lightness: Double {
        let y = luminance
        return y <= 216.0 / 24389 ? y * 24389 / 27 : 116 * cbrt(y) - 16
    }

    /// WCAG contrast ratio against another color, 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// What the grounds of the floating layers and the library window are made of (T7): glass with an underlay under it
/// and a tint in it, then a flat veil over the glass, under the content. The app's `Palette` takes its numbers from
/// here.
///
/// The glass lays a light film of its own over whatever sits under it, so the underlay cannot darken the ground:
/// with the window's ground opaque the dark library still measured L* 24 on a white desktop. The glass's output is
/// therefore taken from that measurement (`glassOnWhite`, `glassOnBlack`) and only the veil over it is computed, as
/// a plain blend.
public struct GroundRecipe: Sendable {
    public let underlay: UInt32
    public let underlayAlpha: Double
    public let tint: UInt32
    public let tintAlpha: Double
    /// Over the glass and under the content; the cells sit on it.
    public let veil: UInt32
    public let veilAlpha: Double
    /// The gray the glass gave (sRGB value) with a white and with a black desktop behind the window.
    public let glassOnWhite: Double
    public let glassOnBlack: Double
    /// The wash of a cell on the ground (`Palette.raised`).
    public let cell: UInt32
    public let cellAlpha: Double
    /// Washes of the same ink as the cell (white in dark, near-black in light), as `Palette` draws them (T8.3): a row
    /// or button under the pointer, a row pressed, the selected row, a round control at rest and under the pointer.
    public let hoverAlpha: Double
    public let pressedAlpha: Double
    public let selectedAlpha: Double
    public let controlAlpha: Double
    public let controlHoverAlpha: Double

    /// The glass with `background` behind the window: between the two measured ends it is taken as linear in the
    /// background, as a blend is.
    public func glass(over background: RGB) -> RGB {
        func channel(_ value: Double) -> Double { glassOnBlack + (glassOnWhite - glassOnBlack) * value / 255 }
        return RGB(channel(background.r), channel(background.g), channel(background.b))
    }

    /// The ground as it looks with `background` behind the window: the veil over the glass.
    public func ground(over background: RGB) -> RGB {
        RGB(hex: veil).over(glass(over: background), alpha: veilAlpha)
    }

    /// A cell on that ground.
    public func cell(over background: RGB) -> RGB {
        RGB(hex: cell).over(ground(over: background), alpha: cellAlpha)
    }

    /// A wash of the cell's ink with `alpha` coverage over `base`.
    public func wash(_ alpha: Double, over base: RGB) -> RGB { RGB(hex: cell).over(base, alpha: alpha) }

    /// A row's fill under the pointer, on the ground.
    public func hover(over background: RGB) -> RGB { wash(hoverAlpha, over: ground(over: background)) }

    /// A round control's fill at rest and under the pointer, on the ground.
    public func control(over background: RGB) -> RGB { wash(controlAlpha, over: ground(over: background)) }
    public func controlHover(over background: RGB) -> RGB { wash(controlHoverAlpha, over: ground(over: background)) }

    /// Glass measured at L* 24.5 on white and 12.2 on black; the veil brings it to about 13.7 and 9.1.
    public static let dark = GroundRecipe(
        underlay: 0x1C1E22, underlayAlpha: 0.95, tint: 0x000000, tintAlpha: 0.10, veil: 0x141619, veilAlpha: 0.65,
        glassOnWhite: 58, glassOnBlack: 32, cell: 0xFFFFFF, cellAlpha: 0.045,
        hoverAlpha: 0.12, pressedAlpha: 0.20, selectedAlpha: 0.16, controlAlpha: 0.06, controlHoverAlpha: 0.14)
    /// Glass measured at L* 94.5 on white and 98.0 on black, already on target: no veil.
    public static let light = GroundRecipe(
        underlay: 0xECEEF1, underlayAlpha: 0.93, tint: 0xFFFFFF, tintAlpha: 0.25, veil: 0x000000, veilAlpha: 0,
        glassOnWhite: 239, glassOnBlack: 249, cell: 0x14181E, cellAlpha: 0.06,
        hoverAlpha: 0.14, pressedAlpha: 0.22, selectedAlpha: 0.16, controlAlpha: 0.06, controlHoverAlpha: 0.14)
}

/// The lime button's states (T8.3): the fill at rest, under the pointer and pressed, and what the hover adds.
public enum LimeRecipe {
    public static let rest: UInt32 = 0xC6F06A
    public static let hover: UInt32 = 0xD6F78C
    public static let pressed: UInt32 = 0xB2DA55
    /// The button under the pointer grows a little, pressed it sinks.
    public static let hoverScale = 1.02
    public static let pressedScale = 0.97
    /// The 1 pt inner border (white) and the glow (the rest lime) around a hovered button.
    public static let rimAlpha = 0.35
    public static let glowAlpha = 0.28
    public static let glowRadius = 10.0
}
