import Foundation

/// How a click changes the selection of the sidebar.
public enum SelectionGesture: Sendable {
    /// A plain click: only this row.
    case replace
    /// ⌘-click: this row joins the selection or leaves it.
    case toggle
    /// ⇧-click: every row from the anchor to this one.
    case extend
}

/// The rows selected in the sidebar (by `ThreadRow.id`), in the order the list shows them.
public struct ThreadSelection: Equatable, Sendable {
    public private(set) var ids: [String]
    /// Where a ⇧-click starts: the row last picked without ⇧.
    public private(set) var anchor: String?

    public init(ids: [String] = [], anchor: String? = nil) {
        self.ids = ids
        self.anchor = anchor
    }

    /// `order` is every row on screen, top to bottom. A row that is not in it changes nothing.
    public mutating func apply(_ gesture: SelectionGesture, to id: String, order: [String]) {
        guard let index = order.firstIndex(of: id) else { return }
        switch gesture {
        case .replace:
            ids = [id]
            anchor = id
        case .toggle:
            if ids.contains(id) {
                // The last row cannot be taken out: a library window always shows something.
                if ids.count > 1 { ids.removeAll { $0 == id } }
            } else {
                ids = order.filter { $0 == id || ids.contains($0) }
            }
            anchor = id
        case .extend:
            guard let from = anchor.flatMap({ order.firstIndex(of: $0) }) else {
                ids = [id]
                anchor = id
                return
            }
            ids = Array(order[min(from, index)...max(from, index)])
        }
    }

    /// Where the selection leads: one row opens its thread, several open the items they cover.
    /// `rows` are all rows on screen (an open session's children included).
    public func route(rows: [ThreadRow]) -> Route? {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let picked = ids.compactMap { byID[$0] }
        guard let first = picked.first else { return nil }
        if picked.count == 1 { return .thread(first.entryIDs) }
        var seen: Set<String> = []
        let items = picked.flatMap(\.entryIDs).filter { seen.insert($0).inserted }
        return items.count == 1 ? .thread(items) : .selection(items)
    }

    /// The rows a route marks in the list when the selection itself says nothing: the row of the thread.
    public static func marked(by route: Route, rows: [ThreadRow]) -> [String] {
        switch route {
        case .thread(let ids):
            let set = Set(ids)
            return rows.first { Set($0.entryIDs) == set }.map { [$0.id] } ?? []
        case .selection(let ids):
            let set = Set(ids)
            return rows.filter { !$0.entryIDs.isEmpty && Set($0.entryIDs).isSubset(of: set) }.map(\.id)
        case .settings, .welcome:
            return []
        }
    }
}

/// Which rows the sidebar shows and how the arrow keys walk them.
public enum ThreadNavigation {
    /// A session row is open when it is the open session, unless the person closed it; any other one only when the
    /// person opened it. `flipped` holds the sessions whose state the person changed.
    public static func isExpanded(_ row: ThreadRow, flipped: Set<String>) -> Bool {
        guard case .session(let open) = row.kind else { return false }
        return open != flipped.contains(row.id)
    }

    /// Every row on screen, top to bottom: a session's children follow it while it is open.
    public static func visible(_ sections: [DaySection], flipped: Set<String>) -> [ThreadRow] {
        var rows: [ThreadRow] = []
        for row in sections.flatMap(\.rows) {
            rows.append(row)
            if isExpanded(row, flipped: flipped) { rows.append(contentsOf: row.children) }
        }
        return rows
    }

    /// The row an arrow key lands on: `delta` rows down (negative: up), stopping at the ends. With nothing
    /// selected, down lands on the first row and up on the last.
    public static func step(from id: String?, by delta: Int, in order: [String]) -> String? {
        guard !order.isEmpty else { return nil }
        guard let id, let index = order.firstIndex(of: id) else { return delta >= 0 ? order.first : order.last }
        return order[min(max(index + delta, 0), order.count - 1)]
    }

    /// The row to open after `removed` leave the list: the one that took the place of the first removed row, else the
    /// one above it.
    public static func neighbor(afterRemoving removed: Set<String>, in order: [String]) -> String? {
        guard let first = order.firstIndex(where: removed.contains) else { return nil }
        let after = order[(first + 1)...].first { !removed.contains($0) }
        return after ?? order[..<first].last { !removed.contains($0) }
    }
}

/// What a row says first about its thread (T4.3): the most pressing state wins.
public enum ThreadStatus: Equatable, Sendable {
    case reading
    case failed(Int)
    case writing
    case unseen
    /// `summary`: the answers are only the summary.
    case answers(Int, summary: Bool)
    case none

    /// Reading before failed before writing before unseen before answers. `failed` counts items that could not be
    /// read; `answers` is the number of chats with something in them.
    public static func resolve(
        reading: Int, failed: Int, writing: Bool, unseen: Bool, answers: Int, summaryOnly: Bool
    ) -> ThreadStatus {
        if reading > 0 { return .reading }
        if failed > 0 { return .failed(failed) }
        if writing { return .writing }
        if unseen { return .unseen }
        if answers > 0 { return .answers(answers, summary: summaryOnly) }
        return .none
    }

    public var label: String? {
        switch self {
        case .reading: "Reading…"
        case .failed(let count): count == 1 ? "Couldn't read" : "\(count) couldn't be read"
        case .writing: "Writing"
        case .unseen: "New answer"
        case .answers(let count, let summary):
            if summary, count == 1 { "Summary" } else { count == 1 ? "1 answer" : "\(count) answers" }
        case .none: nil
        }
    }
}

/// The window's layout rules.
public enum LibraryLayout {
    /// Below this width a transcript drawer takes the room of the sidebar.
    public static let drawerWidth: Double = 1180

    /// The sidebar shows when the person wants it, unless a drawer is open in a window narrower than `drawerWidth`.
    public static func sidebarShown(wanted: Bool, width: Double, drawerOpen: Bool) -> Bool {
        wanted && !(drawerOpen && width < drawerWidth)
    }
}
