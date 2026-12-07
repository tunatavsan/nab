import CoreGraphics
import Foundation

/// Which key hints stay on a line that is too narrow for all of them, and how a key is split into caps.
public enum HintFit {
    /// The Ask window's hints, most important first: what is lost last is first in the list.
    public static let askOrder = ["esc", "⌘.", "⌘↩", "⇥", "⌘P", "⌘O", "⌘C"]

    /// Where an Ask hint stands in `askOrder` (0 is kept longest); a key not in it goes first to drop.
    public static func askPriority(_ key: String) -> Int {
        askOrder.firstIndex(of: key) ?? askOrder.count
    }

    /// The caps of a key: one for a single key (`esc`, `⇥`, `↑↓`), one per key for a ⌘ combination (`⌘P` is `⌘` and
    /// `P`).
    public static func caps(of key: String) -> [String] {
        guard key.count > 1, key.hasPrefix("⌘") else { return [key] }
        return ["⌘", String(key.dropFirst())]
    }

    /// The indices of the hints that stay, in their own order. While the row is wider than `available`, the hint
    /// with the largest priority number goes (the later one when two tie); at least one always stays. `widths` are
    /// the hints' own widths, `spacing` the gap between two.
    public static func keep(widths: [CGFloat], priorities: [Int], available: CGFloat, spacing: CGFloat) -> [Int] {
        var kept = Array(widths.indices)
        func total() -> CGFloat {
            kept.reduce(0) { $0 + widths[$1] } + spacing * CGFloat(max(kept.count - 1, 0))
        }
        while kept.count > 1, total() > available {
            let worst = kept.max { (priorities[$0], $0) < (priorities[$1], $1) }!
            kept.removeAll { $0 == worst }
        }
        return kept
    }
}
