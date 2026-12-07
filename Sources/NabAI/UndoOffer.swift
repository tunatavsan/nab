import Foundation

/// What a reset replaced, kept for a short while so one click puts it back (S-19).
public struct UndoOffer<Value>: Identifiable {
    /// How long "Undo" stays on offer.
    public static var window: TimeInterval { 8 }

    public let id = UUID()
    public let previous: Value
    public let offeredAt: Date

    public init(previous: Value, at now: Date = .now) {
        self.previous = previous
        offeredAt = now
    }

    /// Whether "Undo" still shows at `now`.
    public func isLive(at now: Date) -> Bool { now.timeIntervalSince(offeredAt) < Self.window }
}

extension UndoOffer: Equatable where Value: Equatable {}
