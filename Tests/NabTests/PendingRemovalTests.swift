import Testing

@testable import NabCore

@Suite("A removal waits before it deletes")
struct PendingRemovalTests {
    private let start = ContinuousClock.now

    private func after(_ seconds: Double) -> ContinuousClock.Instant { start + .seconds(seconds) }

    @Test func aRemovalDeletesWhenItsTimeRunsOut() {
        var pending = PendingRemoval<String>()
        pending.plan(["a": "old a", "b": "old b"], at: start)
        let early = pending.expire(at: after(5.9))
        #expect(early.isEmpty)
        let due = pending.expire(at: after(6))
        #expect(due.count == 1)
        #expect(Set(due[0].items.keys) == ["a", "b"])
        #expect(pending.isEmpty)
        let later = pending.expire(at: after(60))
        #expect(later.isEmpty)
    }

    @Test func undoBringsTheGroupBack() {
        var pending = PendingRemoval<String>()
        let token = pending.plan(["a": "old a"], at: start)!
        let group = pending.undo(token, at: after(3))
        #expect(group?.items == ["a": "old a"])
        #expect(pending.isEmpty)
        let later = pending.expire(at: after(60))
        #expect(later.isEmpty)
    }

    @Test func undoComesTooLateOnceTheTimeRanOut() {
        var pending = PendingRemoval<String>()
        let token = pending.plan(["a": "old a"], at: start)!
        let late = pending.undo(token, at: after(6))
        let unknown = pending.undo(token + 1, at: after(1))
        #expect(late == nil)
        #expect(unknown == nil)
    }

    @Test func quittingDeletesWhatStillWaits() {
        var pending = PendingRemoval<String>()
        pending.plan(["a": "old a"], at: start)
        pending.plan(["b": "old b"], at: after(4))
        let flushed = pending.flush()
        #expect(flushed.flatMap { $0.items.keys }.sorted() == ["a", "b"])
        #expect(pending.isEmpty)
    }

    @Test func aNewWriteUnderTheSameIdCancelsTheWaitingRemoval() {
        var pending = PendingRemoval<String>()
        let token = pending.plan(["a": "old a", "b": "old b"], at: start)!
        let cancelled = pending.write("a")
        let unknown = pending.write("zzz")
        #expect(cancelled)
        #expect(!unknown)
        #expect(!pending.contains("a"))
        // The cancelled key is neither deleted nor brought back; its neighbour still is.
        let due = pending.expire(at: after(6))
        #expect(due.flatMap { $0.items.keys } == ["b"])
        let undone = pending.undo(token, at: after(1))
        #expect(undone == nil)
    }

    @Test func cancellingTheLastKeyEndsTheGroup() {
        var pending = PendingRemoval<String>()
        let token = pending.plan(["a": "old a"], at: start)!
        let cancelled = pending.write("a")
        #expect(cancelled)
        #expect(pending.group(token) == nil)
        #expect(pending.nextDeadline == nil)
    }

    @Test func removingAgainMovesTheKeyToTheNewGroup() {
        var pending = PendingRemoval<String>()
        let first = pending.plan(["a": "first"], at: start)!
        let second = pending.plan(["a": "second"], at: after(4))!
        #expect(pending.group(first) == nil)
        let early = pending.expire(at: after(7))
        #expect(early.isEmpty)
        let back = pending.undo(second, at: after(8))
        #expect(back?.items == ["a": "second"])
    }

    @Test func recognizedItemsComeBackWithTheirRecord() {
        var pending = PendingRemoval<String>()
        pending.plan(["chat1": "about a", "chat2": "about b"], at: start)
        let back = pending.restore(at: after(2)) { $0 == "about a" }
        #expect(back == ["chat1": "about a"])
        let due = pending.expire(at: after(6))
        #expect(due.flatMap { $0.items.keys } == ["chat2"])
    }

    @Test func aConfirmationShowsInTheLibraryWindowOnlyWhileItIsInFront() {
        #expect(FeedbackPlace.of(libraryFront: true, working: false, hasAction: false) == .window)
        #expect(FeedbackPlace.of(libraryFront: false, working: false, hasAction: false) == .rack)
    }

    @Test func progressAndActionCardsStayInTheRack() {
        #expect(FeedbackPlace.of(libraryFront: true, working: true, hasAction: false) == .rack)
        #expect(FeedbackPlace.of(libraryFront: true, working: false, hasAction: true) == .rack)
    }
}
