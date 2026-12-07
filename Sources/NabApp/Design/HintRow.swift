import NabCore
import SwiftUI

/// The caps of one shortcut side by side: `⌘` and `1`.
struct KeyCapGroup: View {
    let keys: [String]

    init(_ keys: [String]) { self.keys = keys }

    var body: some View {
        HStack(spacing: HintMetrics.capSpacing) {
            ForEach(Array(keys.enumerated()), id: \.offset) { KeyCap($0.element, size: .small) }
        }
    }
}

/// One entry of a hint row: a key (none for a plain note) and what it does. A lower priority number stays longer.
struct HintItem: Identifiable {
    let key: String?
    let label: String
    let priority: Int
    var id: String { (key ?? "") + label }
}

/// The key hints under a field, as one row: a cap (or caps) and a label per hint, all on one centre line, the row
/// centred in the width it is given. It never wraps: when the hints do not fit, the one with the lowest priority
/// goes first (`HintFit.keep`).
struct HintRow: View {
    let items: [HintItem]
    var secondary = false
    @State private var widths: [String: CGFloat] = [:]
    @State private var available: CGFloat = 0

    var body: some View {
        let measured = items.allSatisfy { widths[$0.id] != nil }
        let kept =
            measured && available > 0
            ? HintFit.keep(
                widths: items.map { widths[$0.id] ?? 0 }, priorities: items.map(\.priority), available: available,
                spacing: HintMetrics.pairSpacing) : Array(items.indices)
        HStack(alignment: .center, spacing: HintMetrics.pairSpacing) {
            ForEach(kept, id: \.self) { pair(items[$0]) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: HintMetrics.height)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            available = $0
        }
        .overlay {
            // Every hint's own width, measured out of sight.
            HStack(spacing: HintMetrics.pairSpacing) {
                ForEach(items) { item in
                    pair(item)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            widths[item.id] = $0
                        }
                }
            }
            .fixedSize()
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func pair(_ item: HintItem) -> some View {
        HStack(alignment: .center, spacing: HintMetrics.keyLabelSpacing) {
            if let key = item.key {
                // The cap's 1 pt edge sits below it; the same above keeps the cap centred on the line.
                KeyCapGroup(HintFit.caps(of: key)).padding(.top, 1)
            }
            Text(item.label)
                .font(Typeface.meta)
                .foregroundStyle(item.key == nil || secondary ? Palette.inkTertiary : Palette.inkSecondary)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(height: HintMetrics.capHeight, alignment: .center)
    }
}
