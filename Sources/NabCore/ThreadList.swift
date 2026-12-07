import Foundation

/// One line of the library's timeline: a session, a single item, or a chat across several items.
public struct ThreadRow: Identifiable, Sendable, Equatable {
    /// `chat`: a chat about several items that matches no session's set of items.
    public enum Kind: Sendable, Equatable {
        case session(open: Bool)
        case item, chat
    }

    /// `Conversation.id(for: entryIDs)`.
    public let id: String
    public let entryIDs: [String]
    public let kind: Kind
    /// Only for a session: its items, in the order they were added.
    public let children: [ThreadRow]
    /// What orders the row: the last activity of a session, `addedAt` of an item, `updatedAt` of a chat.
    public let date: Date
    /// The chats with something in them that belong to this set of items (and, for a session, to its children).
    public let answers: Int
}

/// A calendar day of rows, newest first. The open session stands apart in a section of its own before the days.
public struct DaySection: Identifiable, Sendable, Equatable {
    /// The id of the section that holds the open session.
    public static let openID = Date.distantFuture

    public let id: Date
    public let title: String
    public let rows: [ThreadRow]
}

/// What the timeline lists.
public enum ThreadFilter: Hashable, Sendable {
    /// `source` holds a `SourceKind.rawValue`.
    case all, answers
    case source(String)
}

/// The library's one timeline (replaces `HomeLayout`): pure, so every rule is a test.
public enum ThreadList {
    /// The title of the section that holds the open session.
    public static let openTitle = "This session"

    public static func rows(
        entries: [Entry], sessions: [SessionGroup], chats: [Conversation], filter: ThreadFilter = .all,
        openSessionID: String? = nil, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current
    ) -> [DaySection] {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Chats that say something and are about items that are still in the library.
        let live = chats.filter {
            !$0.entryIDs.isEmpty && !$0.messages.isEmpty && $0.entryIDs.allSatisfy { byID[$0] != nil }
        }
        var chatsBySet: [Set<String>: [Conversation]] = [:]
        for chat in live { chatsBySet[Set(chat.entryIDs), default: []].append(chat) }

        func item(_ entry: Entry) -> ThreadRow {
            let own = chatsBySet[[entry.id]] ?? []
            return ThreadRow(
                id: Conversation.id(for: [entry.id]), entryIDs: [entry.id], kind: .item, children: [],
                date: entry.addedAt, answers: own.count)
        }

        var rows: [ThreadRow] = []
        var setsOfSessions: Set<Set<String>> = []
        for group in sessions {
            let members = group.entryIDs.compactMap { byID[$0] }.sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
            guard !members.isEmpty else { continue }
            let ids = members.map(\.id)
            setsOfSessions.insert(Set(ids))
            if members.count == 1 {
                rows.append(item(members[0]))
                continue
            }
            let children = members.map(item)
            let own = chatsBySet[Set(ids)] ?? []
            let last =
                ([group.end] + own.map(\.updatedAt)
                + children.flatMap { child in
                    (chatsBySet[Set(child.entryIDs)] ?? []).map(\.updatedAt)
                }).max() ?? group.end
            rows.append(
                ThreadRow(
                    id: Conversation.id(for: ids), entryIDs: ids, kind: .session(open: group.id == openSessionID),
                    children: children, date: last, answers: own.count + children.reduce(0) { $0 + $1.answers }))
        }
        let grouped = Set(sessions.flatMap(\.entryIDs))
        // An entry no session lists still shows as an item.
        for entry in entries where !grouped.contains(entry.id) { rows.append(item(entry)) }
        for chat in live where chat.entryIDs.count > 1 && !setsOfSessions.contains(Set(chat.entryIDs)) {
            rows.append(
                ThreadRow(
                    id: Conversation.id(for: chat.entryIDs), entryIDs: chat.entryIDs, kind: .chat, children: [],
                    date: chat.updatedAt, answers: 1))
        }

        rows = rows.compactMap { filtered($0, by: filter, byID) }

        func newer(_ a: ThreadRow, _ b: ThreadRow) -> Bool { (a.date, a.id) > (b.date, b.id) }
        let pinned = rows.filter { $0.kind == .session(open: true) }.sorted(by: newer)
        var buckets: [Date: [ThreadRow]] = [:]
        for row in rows where row.kind != .session(open: true) {
            buckets[calendar.startOfDay(for: row.date), default: []].append(row)
        }
        var sections: [DaySection] = []
        if !pinned.isEmpty { sections.append(DaySection(id: DaySection.openID, title: openTitle, rows: pinned)) }
        for day in buckets.keys.sorted(by: >) {
            sections.append(
                DaySection(
                    id: day, title: dayTitle(day, now: now, calendar: calendar, locale: locale),
                    rows: (buckets[day] ?? []).sorted(by: newer)))
        }
        return sections
    }

    private static func filtered(_ row: ThreadRow, by filter: ThreadFilter, _ byID: [String: Entry]) -> ThreadRow? {
        switch filter {
        case .all: return row
        case .answers: return row.answers > 0 ? row : nil
        case .source(let kind):
            func matches(_ id: String) -> Bool { byID[id]?.source.rawValue == kind }
            guard row.entryIDs.contains(where: matches) else { return nil }
            guard case .session = row.kind else { return row }
            return ThreadRow(
                id: row.id, entryIDs: row.entryIDs, kind: row.kind,
                children: row.children.filter { $0.entryIDs.contains(where: matches) }, date: row.date,
                answers: row.answers)
        }
    }

    /// The source kinds present in the library, most items first (ties by name), for the Source filter.
    public static func sources(in entries: [Entry]) -> [String] {
        var counts: [String: Int] = [:]
        for entry in entries { counts[entry.source.rawValue, default: 0] += 1 }
        return counts.keys.sorted { (counts[$0]!, $1) > (counts[$1]!, $0) }
    }

    /// "Today", "Yesterday", the weekday within the last week, else the date.
    public static func dayTitle(_ day: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let today = calendar.startOfDay(for: now)
        let ago = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch ago {
        case ...0: return "Today"
        case 1: return "Yesterday"
        case 2...6: return day.formatted(style.weekday(.wide))
        default:
            style = style.day().month(.abbreviated)
            if !calendar.isDate(day, equalTo: today, toGranularity: .year) { style = style.year() }
            return day.formatted(style)
        }
    }
}
