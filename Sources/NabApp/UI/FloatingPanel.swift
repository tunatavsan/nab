import AppKit
import CoreImage
import NabCore
import SwiftUI

/// A borderless, transparent panel for SwiftUI content that draws its own glass. It never activates
/// Nab, so the browser stays in front and keeps its tab selected. Opens and closes with a Core
/// Animation spring (see `WindowMotion`).
final class FloatingPanel: NSPanel {
    private let host: NSView
    private var motionToken = 0
    /// The window the content borrows while it drops toward the menu bar icon (T8.8); nil otherwise.
    private var stage: NSPanel?
    private var fading = false

    /// `cornerRadius` is the radius of a glass ring that fills the whole panel. Glass leaves a faint fill over the
    /// entire window and the system shadow is cut from it, so without the clip a square shadow shows behind the
    /// rounded glass (screenshots of the window alone do not show it).
    init<Content: View>(
        size: NSSize, level: NSWindow.Level = .popUpMenu, cornerRadius: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        let hosting = NSHostingView(rootView: content())
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        if let cornerRadius, let layer = hosting.layer {
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }
        host = hosting
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: true)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none
        contentView = hosting
    }

    /// True during the dismiss animation, while the panel is still on screen but on its way out.
    var isClosing: Bool { fading || stage != nil || host.layer?.animation(forKey: "nab.close") != nil }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Top edge just under `anchor`, centered on it. If the icon is hidden (behind the notch or off a
    /// crowded menu bar, or not placed yet), the panel goes to the top-right corner of the main screen.
    func place(below anchor: NSRect?, gap: CGFloat = 6) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? .zero
        // Before the status item has been laid out its window sits at the screen origin; a real icon is in
        // the menu bar, above the visible frame.
        let anchor = anchor.flatMap { $0.minY >= visible.maxY - 1 ? $0 : nil }
        let notch: NSRect? = {
            guard let screen, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
                return nil
            }
            return NSRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
        }()
        let x: CGFloat
        if let anchor, anchor.minX >= visible.minX, anchor.maxX <= visible.maxX, !(notch?.intersects(anchor) ?? false) {
            x = anchor.midX - frame.width / 2
        } else {
            x = visible.maxX - frame.width
        }
        let top = min(anchor?.minY ?? visible.maxY, visible.maxY) - gap
        setFrameOrigin(NSPoint(x: min(max(x, visible.minX + 8), visible.maxX - frame.width - 8), y: top - frame.height))
    }

    /// Top centre of `screen` (by default the screen under the mouse), `offset` below the top of its visible frame.
    func placeTopCenter(offset: CGFloat = 80, on screen: NSScreen? = nil) {
        let mouse = NSEvent.mouseLocation
        let screen =
            screen ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? .zero
        setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.maxY - offset - frame.height))
    }

    /// The top left corner, in screen coordinates.
    var topLeft: NSPoint { NSPoint(x: frame.minX, y: frame.maxY) }

    /// Sizes the panel to its content's fitting size, keeping the top edge where it is.
    func fitContent() {
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        setFrame(
            NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
        invalidateShadow()
    }

    /// Changes height in one step, keeping the top edge where it is, unless the bottom would go below the screen's
    /// visible frame: then the whole panel moves up by what is missing.
    func setHeight(_ height: CGFloat) {
        guard abs(frame.height - height) > 0.5 else { return }
        var next = frame
        var top = frame.maxY
        if let visible = (screen ?? NSScreen.main)?.visibleFrame {
            top = AskLayout.fittedTop(top: top, height: height, visibleMinY: visible.minY, visibleMaxY: visible.maxY)
        }
        next.origin.y = top - height
        next.size.height = height
        setFrame(next, display: true, animate: false)
        invalidateShadow()
    }

    /// `probe` names the open animation for `NAB_FRAME_PROBE`.
    func present(reduceMotion: Bool = LightMotion.reduceMotion, probe: String? = nil) {
        motionToken += 1
        let wasVisible = isVisible
        // Reopened while lifting out: the close animation holds its last frame (collapsed, transparent) until
        // removed, so the panel would stay invisible. Drop it and open again.
        let closing = isClosing
        if closing {
            fading = false
            endDrop()
            host.layer?.removeAllAnimations()
        }
        host.layoutSubtreeIfNeeded()
        alphaValue = 1
        orderFrontRegardless()
        invalidateShadow()
        guard !wasVisible || closing, !reduceMotion, let layer = host.layer else { return }
        layer.removeAllAnimations()

        let spring = WindowMotion.layerSpring(response: WindowMotion.openResponse, damping: WindowMotion.openDamping)
        spring.fromValue = WindowMotion.collapsed(size: host.bounds.size)
        spring.toValue = CATransform3DIdentity
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.14
        fade.preferredFrameRateRange = WindowMotion.frameRate
        // The shadow taken when the panel came on screen saw it collapsed and transparent; take it again at rest.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.invalidateShadow() }
        }
        layer.add(spring, forKey: "nab.open.transform")
        layer.add(fade, forKey: "nab.open.opacity")
        CATransaction.commit()
        if let probe { FrameProbe.shared.watch(host, label: probe, for: spring.duration) }
    }

    func dismiss(
        reduceMotion: Bool = LightMotion.reduceMotion, probe: String? = nil,
        completion: (() -> Void)? = nil
    ) {
        guard isVisible, !isClosing else {
            completion?()
            return
        }
        motionToken += 1
        let token = motionToken
        guard !reduceMotion, let layer = host.layer else {
            orderOut(nil)
            completion?()
            return
        }
        let spring = WindowMotion.layerSpring(response: WindowMotion.closeResponse, damping: WindowMotion.closeDamping)
        spring.fromValue = CATransform3DIdentity
        spring.toValue = WindowMotion.collapsed(size: host.bounds.size)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = 0.04
        fade.duration = 0.14
        // The fade ends 20 ms before the group; without holding its end value the panel flashed back to full
        // opacity for those last two frames before `orderOut`.
        fade.fillMode = .forwards
        spring.fillMode = .forwards
        let group = CAAnimationGroup()
        group.animations = [spring, fade]
        group.duration = 0.2
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        group.preferredFrameRateRange = WindowMotion.frameRate
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.motionToken == token else { return }
                self.orderOut(nil)
                layer.removeAllAnimations()
                completion?()
            }
        }
        layer.add(group, forKey: "nab.close")
        CATransaction.commit()
        if let probe { FrameProbe.shared.watch(host, label: probe, for: group.duration) }
    }

    /// Fades out and goes (T8.8, Reduce Motion): no scale, no drop.
    func dismissFading(duration: TimeInterval = DropMotion.fade) {
        guard isVisible, !isClosing else { return }
        motionToken += 1
        let token = motionToken
        fading = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.motionToken == token else { return }
                self.fading = false
                self.orderOut(nil)
                self.alphaValue = 1
            }
        }
    }

    /// Drops toward `anchor` (the menu bar icon, in screen coordinates): scale 1 to `DropMotion.endScale` about the
    /// point under the icon, blur 0 to `DropMotion.blur`, opacity 1 to 0, over `DropMotion.duration`. The content is
    /// carried by a clear stage window big enough to hold the whole way, since this window's own frame would cut it.
    func dismissToward(_ anchor: NSRect, completion: (() -> Void)? = nil) {
        guard isVisible, !isClosing, let layer = host.layer else {
            completion?()
            return
        }
        motionToken += 1
        let token = motionToken
        host.layoutSubtreeIfNeeded()
        let target = NSPoint(x: anchor.midX, y: anchor.minY)
        let stageFrame = frame.union(NSRect(x: target.x - 1, y: target.y - 1, width: 2, height: 2))
        let carrier = NSPanel(
            contentRect: stageFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        carrier.isOpaque = false
        carrier.backgroundColor = .clear
        carrier.hasShadow = false
        carrier.level = level
        carrier.collectionBehavior = collectionBehavior
        carrier.ignoresMouseEvents = true
        carrier.animationBehavior = .none
        let ground = NSView(frame: NSRect(origin: .zero, size: stageFrame.size))
        carrier.contentView = ground
        host.frame = NSRect(
            x: frame.minX - stageFrame.minX, y: frame.minY - stageFrame.minY, width: frame.width, height: frame.height)
        ground.addSubview(host)
        stage = carrier
        carrier.orderFrontRegardless()
        orderOut(nil)

        // Scale about the target: the layer's transform acts around its centre.
        let size = host.bounds.size
        let offset = CGPoint(x: target.x - frame.minX - size.width / 2, y: target.y - frame.minY - size.height / 2)
        var end = CATransform3DMakeTranslation(offset.x, offset.y, 0)
        end = CATransform3DScale(end, DropMotion.endScale, DropMotion.endScale, 1)
        end = CATransform3DTranslate(end, -offset.x, -offset.y, 0)

        host.layerUsesCoreImageFilters = true
        let blur = CIFilter(name: "CIGaussianBlur")
        blur?.name = "blur"
        blur?.setValue(0, forKey: kCIInputRadiusKey)
        layer.filters = blur.map { [$0] }

        let spring = WindowMotion.layerSpring(response: DropMotion.settleResponse, damping: DropMotion.settleDamping)
        spring.fromValue = CATransform3DIdentity
        spring.toValue = end
        spring.duration = DropMotion.duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = DropMotion.duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        let soften = CABasicAnimation(keyPath: "filters.blur.inputRadius")
        soften.fromValue = 0
        soften.toValue = DropMotion.blur
        soften.duration = DropMotion.duration
        let group = CAAnimationGroup()
        group.animations = blur == nil ? [spring, fade] : [spring, fade, soften]
        group.duration = DropMotion.duration
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        group.preferredFrameRateRange = WindowMotion.frameRate
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.motionToken == token else { return }
                layer.removeAllAnimations()
                self.endDrop()
                completion?()
            }
        }
        layer.add(group, forKey: "nab.close")
        CATransaction.commit()
    }

    /// Gives the content back to this window and takes the stage away.
    private func endDrop() {
        guard let carrier = stage else { return }
        stage = nil
        host.layer?.filters = nil
        contentView = host
        carrier.orderOut(nil)
    }
}

/// Re-runs `apply` whenever an observed property it reads changes.
@MainActor
func observe(_ apply: @escaping @MainActor () -> Void) {
    withObservationTracking(apply) {
        Task { @MainActor in observe(apply) }
    }
}
