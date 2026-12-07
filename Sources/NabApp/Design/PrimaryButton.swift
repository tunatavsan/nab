import NabCore
import SwiftUI

// The lime button (T8.3). Every button that is filled with the accent uses this one style, so the hover looks the
// same everywhere: a lighter lime, a 1 pt white rim, a lime glow, a small grow and the pointing hand. Pressed it goes
// deeper and sinks, with no glow. Keyboard focus is a separate ring. With Reduce Motion on nothing grows or sinks;
// the colors still change.
//
// The label draws its own text, padding and size; the style draws the fill behind it. A selected lime part (a
// segment, a filter chip, the pinned pin) is not a button of this kind: it only takes `Palette.accentHover`.

struct PrimaryButtonStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    /// False while the control is a neutral one that only sometimes turns lime (a send button with nothing to send):
    /// the style then draws nothing and the label keeps its own fill.
    var live = true

    func makeBody(configuration: Configuration) -> some View {
        PrimaryFace(configuration: configuration, shape: shape, live: live)
    }
}

extension PrimaryButtonStyle where S == RoundedRectangle {
    init() { self.init(shape: RoundedRectangle(cornerRadius: Radius.row, style: .continuous)) }
}

private struct PrimaryFace<S: InsettableShape>: View {
    let configuration: ButtonStyleConfiguration
    let shape: S
    let live: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pressed: Bool { configuration.isPressed }
    private var lit: Bool { hovering && enabled && !pressed }

    private var fill: Color {
        pressed ? Palette.accentPressed : lit ? Palette.accentHover : Palette.accent
    }

    private var scale: CGFloat {
        if reduceMotion { return 1 }
        return pressed ? LimeRecipe.pressedScale : lit ? LimeRecipe.hoverScale : 1
    }

    var body: some View {
        configuration.label
            .background {
                if live { shape.fill(fill) }
            }
            .overlay {
                if live, lit { shape.strokeBorder(Palette.accentRim, lineWidth: 1) }
            }
            .overlay {
                if focused { shape.inset(by: -3).stroke(Palette.accentInk, lineWidth: 2) }
            }
            .shadow(color: live && lit ? Palette.accentGlow : .clear, radius: LimeRecipe.glowRadius)
            .scaleEffect(live ? scale : 1)
            .animation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion), value: hovering)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: pressed)
            .onHover { hovering = $0 }
            .pointerStyle(enabled ? .link : nil)
            .focusEffectDisabled()
    }
}
