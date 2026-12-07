import AppKit
import NabCore
import SwiftUI

/// What the pill shows; the Ask window's controller owns it and moves it through `AskPresence`.
@MainActor @Observable
final class PillModel {
    var ids: [String] = []
    var phase: PillPhase = .working
    @ObservationIgnored var open: () -> Void = {}
    @ObservationIgnored var dismiss: () -> Void = {}
}

/// The pill an Ask window steps aside to while its answer is written (T2.3): the first record's picture, its title,
/// the answer's state and a close button. A click brings the window back on the same chat; it never takes focus and
/// never goes away by itself.
struct AskPill: View {
    let model: PillModel
    let assistant: Assistant
    let center: CaptureCenter

    var body: some View {
        let entries = model.ids.compactMap { center.entry($0) }
        let title = PillText.title(names: entries.map(\.title))
        let messages = assistant.conversation(model.ids)?.messages ?? []
        let started = !(messages.last { $0.role == .assistant }?.text.isEmpty ?? true)
        let summary = messages.last { $0.role == .user }?.isSummaryRequest ?? false
        let status = PillText.status(model.phase, started: started, summary: summary)
        HStack(spacing: Space.s) {
            Button(action: model.open) {
                HStack(spacing: Space.s) {
                    if let first = entries.first {
                        Thumbnail(entry: first, width: PillMetrics.thumbWidth, radius: PillMetrics.thumbHeight / 2)
                            .frame(width: PillMetrics.thumbWidth, height: PillMetrics.thumbHeight)
                            .clipShape(Capsule())
                    }
                    Text(title)
                        .font(Typeface.label)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: PillMetrics.titleMaxWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    state(status)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(PillText.accessibilityLabel(title: title, status: status))
            .help("Show the answer")
            Button(action: model.dismiss) {
                Image(systemName: "xmark").font(Typeface.iconSmall).foregroundStyle(Palette.inkTertiary)
                    .frame(width: Space.l, height: Space.l)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.leading, Space.s)
        .padding(.trailing, Space.m)
        .frame(height: PillMetrics.height)
        .ring()
        .fixedSize()
    }

    @ViewBuilder private func state(_ status: String) -> some View {
        switch model.phase {
        case .working:
            ThinkingDots(label: status)
        case .ready:
            HStack(spacing: Space.xs) {
                Circle().fill(Palette.accent).frame(width: Space.s, height: Space.s)
                Text(status).font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
            }
        case .failed:
            Text(status).font(Typeface.meta).foregroundStyle(Palette.error)
        }
    }
}
