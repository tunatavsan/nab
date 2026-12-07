import Foundation
import Testing

@testable import NabCore

@Suite struct PanelMetricsTests {
    private let g = PanelGeometry(
        ring: 6, gap: 6, cellPadding: 10, headerHeight: 18, headerGap: 8, rowHeight: 40, moreHeight: 28,
        emptyHeight: 36, actionsHeight: 50, menuRowHeight: 30, menuPadding: 2, ruleHeight: 9)

    @Test func answersHeightGrowsByARowUpToThree() {
        #expect(PanelLayout.answersHeight(rows: 0, in: g) == 0)
        #expect(PanelLayout.answersHeight(rows: 1, in: g) == CGFloat(20 + 18 + 8 + 40))
        #expect(PanelLayout.answersHeight(rows: 3, in: g) == CGFloat(20 + 18 + 8 + 120))
    }

    @Test func answersHeightStopsAtThreeRows() {
        #expect(PanelLayout.answersHeight(rows: 5, in: g) == PanelLayout.answersHeight(rows: 3, in: g))
    }

    @Test func thePanelAddsTheAnswersCellAndItsGapOnlyWithRows() {
        let without = PanelLayout.height(trayRows: 2, answerRows: 0, in: g)
        #expect(PanelLayout.height(trayRows: 2, answerRows: 1, in: g) == without + 86 + 6)
        #expect(PanelLayout.height(trayRows: 2, answerRows: 7, in: g) == without + 166 + 6)
    }

    @Test func anEmptySessionDropsTheTwoMenuLinesItsTilesTakeOver() {
        #expect(
            PanelLayout.menuHeight(sessionEmpty: false, in: g) - PanelLayout.menuHeight(sessionEmpty: true, in: g)
                == 60)
    }

    @Test func theSessionListShowsFourRowsAndAMoreLine() {
        #expect(PanelLayout.listHeight(rows: 0, in: g) == 36)
        #expect(PanelLayout.listHeight(rows: 4, in: g) == 160)
        #expect(PanelLayout.listHeight(rows: 5, in: g) == CGFloat(160 + 28))
        #expect(PanelLayout.hiddenTrayRows(4) == 0)
        #expect(PanelLayout.hiddenTrayRows(9) == 5)
    }

    @Test func answersListWritingFirstThenUnseenThenTheRestOnceEach() {
        let chats = PanelLayout.answerChats(writing: ["w"], unseen: ["u1", "w"], recent: ["u1", "r1", "r2", "r3"])
        #expect(chats == ["w", "u1", "r1"])
        #expect(PanelLayout.answerChats(writing: [], unseen: [], recent: ["a"]) == ["a"])
        #expect(PanelLayout.answerChats(writing: [], unseen: [], recent: []).isEmpty)
    }

    @Test func aRowSaysWhatStateItsAnswerIsIn() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func line(_ phase: PanelLayout.AnswerPhase, _ age: TimeInterval) -> String {
            PanelLayout.subtitle(
                phase: phase, scope: "1 video", model: "Opus", date: now.addingTimeInterval(-age), now: now,
                calendar: calendar)
        }
        #expect(line(.writing, 5) == "Writing · 1 video")
        #expect(line(.unseen, 20) == "Ready · just now · Opus")
        #expect(line(.unseen, 300) == "Ready · 5 min ago · Opus")
        #expect(line(.unseen, 7300) == "Ready · 2 hr ago · Opus")
        #expect(line(.failed, 120) == "Failed · 2 min ago")
        #expect(line(.read, 300).hasSuffix(" · Opus"))
        #expect(!line(.read, 300).contains("Ready"))
    }
}
