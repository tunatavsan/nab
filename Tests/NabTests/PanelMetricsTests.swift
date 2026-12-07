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

    // MARK: Ground (T7)

    @Test func theColorMathHoldsAtItsEnds() {
        #expect(RGB.white.lightness > 99.9 && RGB.black.lightness < 0.1)
        #expect(abs(RGB.white.contrast(with: .black) - 21) < 0.01)
        #expect(RGB.black.over(.white, alpha: 0.25) == RGB(191.25, 191.25, 191.25))
    }

    @Test func theDarkGroundIsDeepOnWhiteAndNotBlackOnBlack() {
        let white = GroundRecipe.dark.ground(over: .white).lightness
        let black = GroundRecipe.dark.ground(over: .black).lightness
        #expect(white <= 16)
        #expect(black >= 5)
        #expect((3...8).contains(white - black))
    }

    @Test func theLightGroundIsBrightOnBlackAndCloseToItOnWhite() {
        let white = GroundRecipe.light.ground(over: .white).lightness
        let black = GroundRecipe.light.ground(over: .black).lightness
        #expect(black >= 90)
        // Measured, the light glass is a little darker on white than on black; the gap is what counts.
        #expect((3...8).contains(abs(white - black)))
    }

    @Test func onlyTheVeilOverTheGlassMakesTheDarkGroundDeep() {
        // The glass alone, as measured: too light on white.
        #expect(GroundRecipe.dark.glass(over: .white).lightness > 16)
        // With the veil over it: about 13.7 on white, 9.1 on black.
        #expect(abs(GroundRecipe.dark.ground(over: .white).lightness - 13.7) < 0.5)
        #expect(abs(GroundRecipe.dark.ground(over: .black).lightness - 9.1) < 0.5)
        // Light needs none: the ground is the glass.
        #expect(GroundRecipe.light.veilAlpha == 0)
        #expect(GroundRecipe.light.ground(over: .white) == GroundRecipe.light.glass(over: .white))
    }

    @Test func aCellStaysAStepOffTheGroundOnEitherBackground() {
        for recipe in [GroundRecipe.dark, GroundRecipe.light] {
            for background in [RGB.white, RGB.black] {
                let step = abs(recipe.cell(over: background).lightness - recipe.ground(over: background).lightness)
                #expect(step >= 4)
            }
        }
    }

    // MARK: Hover (T8.3)

    private func steps(_ recipe: GroundRecipe, _ background: RGB) -> (ground: Double, cell: Double, control: Double) {
        let hover = recipe.hover(over: background).lightness
        return (
            abs(hover - recipe.ground(over: background).lightness),
            abs(hover - recipe.cell(over: background).lightness),
            abs(recipe.controlHover(over: background).lightness - recipe.control(over: background).lightness)
        )
    }

    @Test func aHoveredRowIsSixStepsOffTheGroundAndOffItsCellOnEitherBackground() {
        for recipe in [GroundRecipe.dark, GroundRecipe.light] {
            for background in [RGB.white, RGB.black] {
                let step = steps(recipe, background)
                #expect(step.ground >= 6)
                #expect(step.cell >= 6)
                #expect(step.control >= 6)
            }
        }
    }

    @Test func aHoverLightensTheDarkGroundAndDarkensTheLightOne() {
        for background in [RGB.white, RGB.black] {
            #expect(
                GroundRecipe.dark.hover(over: background).lightness
                    > GroundRecipe.dark.ground(over: background).lightness)
            #expect(
                GroundRecipe.light.hover(over: background).lightness
                    < GroundRecipe.light.ground(over: background).lightness)
            #expect(
                GroundRecipe.dark.controlHover(over: background).lightness
                    > GroundRecipe.dark.control(over: background).lightness)
            #expect(
                GroundRecipe.light.controlHover(over: background).lightness
                    < GroundRecipe.light.control(over: background).lightness)
        }
    }

    @Test func pressAndSelectionStayStrongerThanHover() {
        for recipe in [GroundRecipe.dark, GroundRecipe.light] {
            #expect(recipe.pressedAlpha > recipe.hoverAlpha)
            #expect(recipe.selectedAlpha > recipe.hoverAlpha)
        }
    }

    @Test func theLimeStatesAreLighterAndDeeperThanTheRestAndKeepTheirInkReadable() {
        #expect(LimeRecipe.rest == 0xC6F06A && LimeRecipe.hover == 0xD6F78C && LimeRecipe.pressed == 0xB2DA55)
        let rest = RGB(hex: LimeRecipe.rest).lightness
        #expect(RGB(hex: LimeRecipe.hover).lightness - rest >= 3)
        #expect(rest - RGB(hex: LimeRecipe.pressed).lightness >= 3)
        let ink = RGB(hex: 0x0F1115)
        for fill in [LimeRecipe.rest, LimeRecipe.hover, LimeRecipe.pressed] {
            #expect(ink.contrast(with: RGB(hex: fill)) >= 7)
        }
        #expect(LimeRecipe.hoverScale == 1.02 && LimeRecipe.pressedScale == 0.97)
        #expect(LimeRecipe.rimAlpha == 0.35 && LimeRecipe.glowAlpha == 0.28 && LimeRecipe.glowRadius == 10)
    }

    @Test func theThreeInksReadOnTheirWorstCell() {
        // The worst cell: the lightest dark one (white behind), the darkest light one (black behind).
        let dark = GroundRecipe.dark.cell(over: .white)
        let light = GroundRecipe.light.cell(over: .black)
        #expect(RGB(hex: 0xE8EAED).contrast(with: dark) >= 7)
        #expect(RGB(hex: 0xC0C6CE).contrast(with: dark) >= 4.5)
        #expect(RGB(hex: 0xB0B7C0).contrast(with: dark) >= 3)
        #expect(RGB(hex: 0x14161A).contrast(with: light) >= 7)
        #expect(RGB(hex: 0x454B53).contrast(with: light) >= 4.5)
        #expect(RGB(hex: 0x5C636C).contrast(with: light) >= 3)
    }

    @Test func arrowKeysWalkTheAnswersThenTheSessionAndStopAtTheEnds() {
        #expect(PanelLayout.keyRows(answers: 2, tray: 6) == 6)
        #expect(PanelLayout.keyRows(answers: 5, tray: 1) == 4)
        #expect(PanelLayout.keyRows(answers: 0, tray: 0) == 0)
        // The first ↓ takes the first row, the first ↑ the last.
        #expect(PanelLayout.step(from: nil, by: 1, rows: 5) == 0)
        #expect(PanelLayout.step(from: nil, by: -1, rows: 5) == 4)
        #expect(PanelLayout.step(from: 1, by: 1, rows: 5) == 2)
        #expect(PanelLayout.step(from: 2, by: -1, rows: 5) == 1)
        // Past either end it stays.
        #expect(PanelLayout.step(from: 4, by: 1, rows: 5) == 4)
        #expect(PanelLayout.step(from: 0, by: -1, rows: 5) == 0)
        // A row that went away (the list shrank) starts over.
        #expect(PanelLayout.step(from: 7, by: 1, rows: 3) == 0)
        #expect(PanelLayout.step(from: nil, by: 1, rows: 0) == nil)
    }
}
