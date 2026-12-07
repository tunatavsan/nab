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

/// What the grounds of the floating layers and the library window are made of (T7): an opaque-ish veil under the
/// glass and a tint over it, so the ground reads the same on a white and on a black background. The app's
/// `Palette` takes its numbers from here; the estimate blends in sRGB and ignores the glass's own lensing, so the
/// measurement of the real surfaces still decides.
public struct GroundRecipe: Sendable {
    public let veil: UInt32
    public let veilAlpha: Double
    public let tint: UInt32
    public let tintAlpha: Double
    /// The wash of a cell on the ground (`Palette.raised`).
    public let cell: UInt32
    public let cellAlpha: Double

    /// The ground as it looks with `background` behind the window.
    public func ground(over background: RGB) -> RGB {
        let veiled = RGB(hex: veil).over(background, alpha: veilAlpha)
        return RGB(hex: tint).over(veiled, alpha: tintAlpha)
    }

    /// A cell on that ground.
    public func cell(over background: RGB) -> RGB {
        RGB(hex: cell).over(ground(over: background), alpha: cellAlpha)
    }

    public static let dark = GroundRecipe(
        veil: 0x1C1E22, veilAlpha: 0.95, tint: 0x000000, tintAlpha: 0.10, cell: 0xFFFFFF, cellAlpha: 0.045)
    public static let light = GroundRecipe(
        veil: 0xECEEF1, veilAlpha: 0.93, tint: 0xFFFFFF, tintAlpha: 0.25, cell: 0x14181E, cellAlpha: 0.06)
}
