import NabCore
import SwiftUI

/// The bottom of the library window: the confirmation of what just happened, and the "Undo" of a removal or a
/// cleared chat for as long as it can be undone (T4.6, U-8). The rack shows the same messages while another window is
/// in front.
struct LibraryToastLayer: View {
    let center: CaptureCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Space.s) {
            Spacer()
            if let toast = center.windowToast {
                ToastPill {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(toast.title).font(Typeface.rowTitle).foregroundStyle(Palette.ink)
                        if !toast.detail.isEmpty {
                            Text(toast.detail).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                        }
                    }
                }
                .id(toast.pulse)
                .transition(.opacity)
            }
            if let undo = center.pendingUndo {
                UndoPill(undo: undo, center: center)
                    .id(undo.token)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.bottom, LibraryMetrics.toastInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(center.pendingUndo != nil)
        .animation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion), value: center.pendingUndo)
        .animation(Motion.resolved(Motion.snap, reduceMotion: reduceMotion), value: center.windowToast?.pulse)
    }
}

private struct ToastPill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, Space.l)
            .frame(minHeight: LibraryMetrics.toastHeight)
            .background(Palette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.lineStrong))
    }
}

private struct UndoPill: View {
    let undo: CaptureCenter.PendingUndo
    let center: CaptureCenter

    private var title: String {
        switch undo.kind {
        case .removed(let count): count == 1 ? "Removed" : "\(count) items removed"
        case .clearedChat: "Chat cleared"
        }
    }

    var body: some View {
        ToastPill {
            HStack(spacing: Space.m) {
                Text(title).font(Typeface.rowTitle).foregroundStyle(Palette.ink)
                NabButton("Undo", kind: .ghost, action: center.undoRemoval)
            }
        }
        .overlay(alignment: .bottom) { countdown }
        .clipShape(Capsule())
        .onAppear { UIProbe.log("toast undo=\(kind) deadline=\(seconds)") }
    }

    private var kind: String {
        switch undo.kind {
        case .removed: "removed"
        case .clearedChat: "cleared"
        }
    }

    private var seconds: Int { max(0, Int(((undo.deadline - .now) / .seconds(1)).rounded(.up))) }

    /// A thin line that runs out as the wait does.
    private var countdown: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
            let left = max(0, min(1, (undo.deadline - .now) / PendingRemoval<Entry>.grace))
            GeometryReader { proxy in
                Capsule().fill(Palette.accentInk).frame(width: proxy.size.width * left)
            }
            .frame(height: LibraryMetrics.toastBar)
        }
    }
}
