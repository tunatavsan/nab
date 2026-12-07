import AppKit
import SwiftUI

/// The three dots left under the menu bar icon when the Ask window drops toward it while an answer is being written
/// (T8.8). It takes no clicks and no focus, lets the mouse through, and is not kept: after `DropMotion.capsuleHold`
/// seconds it fades toward the icon and goes. The icon itself keeps showing that an answer is being written (T3.1).
@MainActor
final class WritingCapsule {
    private var panel: NSPanel?
    private var token = 0

    /// Shows the capsule just under `anchor` (the icon's rect on screen), centred on it.
    func show(under anchor: NSRect) {
        hide()
        token += 1
        let mine = token
        let size = DropMotion.capsule
        let visible = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.frame ?? anchor
        let x = min(max(anchor.midX - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = anchor.minY - DropMotion.capsuleGap - size.height
        let panel = NSPanel(
            contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.setAccessibilityElement(false)
        panel.contentView = NSHostingView(rootView: WritingCapsuleView())
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DropMotion.fade
            panel.animator().alphaValue = 1
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(DropMotion.capsuleHold))
            guard let self, self.token == mine else { return }
            self.fadeAway(toward: anchor)
        }
    }

    /// Gone at once (the window opened again, or another capsule is coming).
    func hide() {
        token += 1
        panel?.orderOut(nil)
        panel = nil
    }

    private func fadeAway(toward anchor: NSRect) {
        guard let panel else { return }
        let mine = token
        var frame = panel.frame
        frame.origin.y = anchor.minY - frame.height
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DropMotion.capsuleFade
            panel.animator().alphaValue = 0
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.token == mine else { return }
                self.hide()
            }
        }
    }
}

private struct WritingCapsuleView: View {
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle().fill(Palette.accent).frame(width: 5, height: 5)
                    .pulsing(low: 0.25, duration: 0.55, delay: Double(index) * 0.18)
            }
        }
        .frame(width: DropMotion.capsule.width, height: DropMotion.capsule.height)
        .groundGlass(in: Capsule(), rim: true)
    }
}
