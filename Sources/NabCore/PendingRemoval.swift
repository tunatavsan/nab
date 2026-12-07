import Foundation

/// Removals that wait before they touch the disk (T4.6). A record or a chat leaves memory at once; what is on disk
/// goes only when its grace time runs out, so "Undo" can bring it all back. The rules are pure: the caller supplies
/// the time and does the deleting.
///
/// - A group that ran out is handed back by `expire` and is then the caller's to delete.
/// - `undo` returns a group that is still waiting; its items are the caller's to put back.
/// - `flush` hands back everything at once, for quitting.
/// - A write under a key that waits cancels that key's removal: the old content is not brought back and the new
///   content is not deleted (ids are deterministic, so the same link or the same set of records lands on the same key).
public struct PendingRemoval<Payload: Sendable>: Sendable {
    public typealias Instant = ContinuousClock.Instant

    /// How long a removal can be undone.
    public static var grace: Duration { .seconds(6) }

    /// What one action removed: the keys (record or chat ids) with whatever the caller needs to put them back.
    public struct Group: Sendable {
        public let token: Int
        public var items: [String: Payload]
        public let deadline: Instant
    }

    public private(set) var groups: [Group] = []
    private var issued = 0

    public init() {}

    public var isEmpty: Bool { groups.isEmpty }

    /// When the first group runs out; nil while nothing waits.
    public var nextDeadline: Instant? { groups.map(\.deadline).min() }

    public func contains(_ key: String) -> Bool { groups.contains { $0.items[key] != nil } }

    public func group(_ token: Int) -> Group? { groups.first { $0.token == token } }

    /// Starts the wait for `items`; the token names the group for `undo`. Nil when there is nothing to remove. A key
    /// that already waits moves to the new group.
    @discardableResult
    public mutating func plan(_ items: [String: Payload], at now: Instant) -> Int? {
        guard !items.isEmpty else { return nil }
        for key in items.keys { _ = write(key) }
        issued += 1
        groups.append(Group(token: issued, items: items, deadline: now + Self.grace))
        return issued
    }

    /// Takes a group back, if it is still within its time. Nil when it ran out, was undone or was cancelled whole.
    public mutating func undo(_ token: Int, at now: Instant) -> Group? {
        guard let index = groups.firstIndex(where: { $0.token == token }), groups[index].deadline > now else {
            return nil
        }
        return groups.remove(at: index)
    }

    /// Takes back the waiting items the caller recognizes (a record came back, so the chats about it come back too).
    public mutating func restore(at now: Instant, where matches: (Payload) -> Bool) -> [String: Payload] {
        var restored: [String: Payload] = [:]
        for index in groups.indices where groups[index].deadline > now {
            for (key, payload) in groups[index].items where matches(payload) {
                restored[key] = payload
                groups[index].items[key] = nil
            }
        }
        groups.removeAll { $0.items.isEmpty }
        return restored
    }

    /// Something was written under `key`: its removal is cancelled. Returns whether one was waiting.
    @discardableResult
    public mutating func write(_ key: String) -> Bool {
        guard let index = groups.firstIndex(where: { $0.items[key] != nil }) else { return false }
        groups[index].items[key] = nil
        if groups[index].items.isEmpty { groups.remove(at: index) }
        return true
    }

    /// The groups whose time ran out; they leave the wait and are the caller's to delete.
    public mutating func expire(at now: Instant) -> [Group] {
        let due = groups.filter { $0.deadline <= now }
        groups.removeAll { $0.deadline <= now }
        return due
    }

    /// Everything that still waits, for quitting: nothing stays behind for the next launch to find.
    public mutating func flush() -> [Group] {
        defer { groups = [] }
        return groups
    }
}

/// A `PendingRemoval` with its clock: it calls `onDue` when a group's time runs out.
@MainActor
public final class RemovalQueue<Payload: Sendable> {
    public private(set) var state = PendingRemoval<Payload>()
    /// Told which groups ran out (not those flushed or undone); the deleting happens here.
    public var onDue: ([PendingRemoval<Payload>.Group]) -> Void = { _ in }
    private let now: () -> ContinuousClock.Instant
    private var timer: Task<Void, Never>?

    public init(now: @escaping () -> ContinuousClock.Instant = { .now }) { self.now = now }

    public var isEmpty: Bool { state.isEmpty }

    @discardableResult
    public func plan(_ items: [String: Payload]) -> Int? {
        let token = state.plan(items, at: now())
        arm()
        return token
    }

    public func undo(_ token: Int) -> PendingRemoval<Payload>.Group? {
        defer { arm() }
        return state.undo(token, at: now())
    }

    public func restore(where matches: (Payload) -> Bool) -> [String: Payload] {
        defer { arm() }
        return state.restore(at: now(), where: matches)
    }

    @discardableResult
    public func write(_ key: String) -> Bool {
        defer { arm() }
        return state.write(key)
    }

    public func flush() -> [PendingRemoval<Payload>.Group] {
        defer { arm() }
        return state.flush()
    }

    private func arm() {
        timer?.cancel()
        timer = nil
        guard let deadline = state.nextDeadline else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            let due = state.expire(at: now())
            arm()
            if !due.isEmpty { onDue(due) }
        }
    }
}

/// Where a short confirmation ("Copied", "New session", "Nothing to copy yet") shows (U-8, U-11): inside the library
/// window while it is the window in front, else in the rack under the menu bar icon. Progress cards and cards with a
/// button stay in the rack, which is where they work.
public enum FeedbackPlace: Equatable, Sendable {
    case window, rack

    public static func of(libraryFront: Bool, working: Bool, hasAction: Bool) -> FeedbackPlace {
        libraryFront && !working && !hasAction ? .window : .rack
    }
}
