import CoreGraphics
import Foundation
import NabCore
import Testing

@Suite("Thread layout")
struct ThreadLayoutTests {
    // MARK: The player's column

    @Test func theColumnIsFortySixPercentOfTheWidth() {
        #expect(ThreadLayout.playerColumn(width: 1400) == 644)
        #expect(ThreadLayout.playerColumn(width: 1200) == 552)
    }

    @Test func theColumnNeverFallsBelowItsFloor() {
        // 46 % of 1020 is 469; the transcript still has room for 480 + 8 + 520.
        #expect(ThreadLayout.playerColumn(width: 1020) == 480)
    }

    @Test func theColumnNeverGrowsPastItsCeiling() {
        #expect(ThreadLayout.playerColumn(width: 2000) == 760)
        #expect(ThreadLayout.playerColumn(width: 1653) == 760)
        #expect(ThreadLayout.playerColumn(width: 1650) < 760)
    }

    @Test func theTranscriptKeepsFiveHundredTwentyPoints() {
        for width in stride(from: CGFloat(1000), through: 2400, by: 20) {
            #expect(width - ThreadLayout.playerColumn(width: width) - 8 >= 520)
        }
        #expect(ThreadLayout.playerColumn(width: 1000) == 472)
        // A gap of other size moves the line with it.
        #expect(ThreadLayout.playerColumn(width: 1000, gap: 0) == 480)
    }

    @Test func aNarrowPageGivesTheColumnNothingNegative() {
        #expect(ThreadLayout.playerColumn(width: 300) == 0)
    }

    // MARK: Beside or above

    @Test func fromAThousandPointsOnThePlayerSitsBesideTheTranscript() {
        #expect(ThreadLayout.arrangement(width: 1000, windowHeight: 800) == .beside(column: 472))
        #expect(ThreadLayout.arrangement(width: 1400, windowHeight: 800) == .beside(column: 644))
    }

    @Test func underAThousandPointsThePlayerMovesAboveTheTranscript() {
        guard case .above = ThreadLayout.arrangement(width: 999, windowHeight: 800) else {
            Issue.record("a 999 pt page must stack")
            return
        }
    }

    @Test func aStackedPlayerFillsTheWidthAt16By9() {
        // 700 - 2 * 16 = 668 wide, 375.75 tall; a tall window allows it (0.46 * 1200 = 552).
        let stacked = ThreadLayout.stackedPlayer(width: 700, windowHeight: 1200)
        #expect(stacked.player.width == 668)
        #expect(abs(stacked.player.height - 668 * 9 / 16) < 0.001)
        #expect(stacked.leftover == 0)
    }

    @Test func aStackedPlayerTakesAtMostFortySixPercentOfTheWindowHeight() {
        let stacked = ThreadLayout.stackedPlayer(width: 940, windowHeight: 700)
        #expect(abs(stacked.player.height - 322) < 0.001)
        #expect(abs(stacked.player.width - 322 * 16 / 9) < 0.001)
        // Wide enough that the height cap is what limits it, never the width.
        #expect(stacked.player.width < 940 - 32)
    }

    @Test func whatIsLeftBesideACappedPlayerIsUsedOnlyWhenItIsWideEnough() {
        // 940: player 572.4 wide, 940 - 32 - 572.4 - 16 = 319.6 left.
        #expect(ThreadLayout.stackedPlayer(width: 940, windowHeight: 700).leftover > 300)
        // 800: 800 - 32 - 572.4 - 16 = 179.6, under the floor.
        #expect(ThreadLayout.stackedPlayer(width: 800, windowHeight: 700).leftover == 0)
    }

    @Test func aStackedPageWithoutHeightHasNoPlayerAndNoCrash() {
        let stacked = ThreadLayout.stackedPlayer(width: 700, windowHeight: -5)
        #expect(stacked.player == .zero)
    }

    // MARK: Moments

    private func answer(_ text: String, failed: Bool = false) -> ChatMessage {
        ChatMessage(role: .assistant, text: text, failed: failed)
    }

    @Test func momentsAreTheTimestampsOfTheAnswersEarliestFirst() {
        let moments = ThreadLayout.moments(in: [
            ChatMessage(role: .user, text: "What is in it? [9:99]"),
            answer("He starts with the setup [12:40]. Then the proof comes at [3:05]."),
        ])
        #expect(moments.map(\.seconds) == [185, 760])
    }

    @Test func eachMomentCarriesTheSentenceItWasQuotedIn() {
        let moments = ThreadLayout.moments(in: [
            answer("He starts with the **setup** [12:40]. Then the proof comes at [3:05]. Done.")
        ])
        #expect(moments.map(\.sentence) == ["Then the proof comes at.", "He starts with the setup."])
    }

    @Test func aCitationAfterTheFullStopBelongsToTheSentenceBeforeIt() {
        let moments = ThreadLayout.moments(in: [answer("It explains the rules. [5:00]")])
        #expect(moments.map(\.sentence) == ["It explains the rules."])
    }

    @Test func listMarkersAreNotPartOfTheSentence() {
        let moments = ThreadLayout.moments(in: [answer("- First point [1:00]\n2. Second point [2:00]")])
        #expect(moments.map(\.sentence) == ["First point", "Second point"])
    }

    @Test func aTimestampIsListedOnceWithItsFirstSentence() {
        let moments = ThreadLayout.moments(in: [answer("Alpha [1:00]."), answer("Beta [1:00]. Gamma [2:00].")])
        #expect(moments.map(\.sentence) == ["Alpha.", "Gamma."])
    }

    @Test func aSentenceKeepsNoSpaceWhereItsTimestampsWere() {
        let moments = ThreadLayout.moments(in: [
            answer("Setup: tick the PATH box [6:12]. Haiku leads [2:40] [7:22] on the same tasks.")
        ])
        #expect(
            moments.map(\.sentence) == [
                "Haiku leads on the same tasks.", "Setup: tick the PATH box.", "Haiku leads on the same tasks.",
            ])
    }

    @Test func failedAndEmptyAnswersAddNothing() {
        let moments = ThreadLayout.moments(in: [answer("Error [1:00]", failed: true), answer("")])
        #expect(moments.isEmpty)
    }

    @Test func aChatWithoutAnswersHasNoMoments() {
        #expect(ThreadLayout.moments(in: []).isEmpty)
        #expect(ThreadLayout.moments(in: [ChatMessage(role: .user, text: "Hi [1:00]")]).isEmpty)
    }

    @Test func aRangeLinksToItsStartAndHoursAreRead() {
        let moments = ThreadLayout.moments(in: [answer("Long part [1:02:03–1:05:00]. Short [3:10–4:02].")])
        #expect(moments.map(\.seconds) == [190, 3723])
    }

    @Test func onlyTheFirstVideoOfAChatIsThisRecords() {
        let moments = ThreadLayout.moments(in: [answer("Other video [2 5:00]. This one [1 6:00]. Plain [7:00].")])
        #expect(moments.map(\.seconds) == [360, 420])
    }

    @Test func aTimestampPastADayIsForged() {
        let moments = ThreadLayout.moments(in: [answer("Late [99:59:59]. Fine [1:00].")])
        #expect(moments.map(\.seconds) == [60])
    }

    @Test func aLongSentenceIsClippedToTwoLinesAtAWord() {
        let long = Array(repeating: "word", count: 60).joined(separator: " ")
        let clipped = ThreadLayout.clip(long)
        #expect(clipped.hasSuffix("…"))
        #expect(clipped.count <= ThreadLayout.sentenceLines * ThreadLayout.charactersPerLine + 1)
        #expect(clipped.dropLast().hasSuffix("word"))
        #expect(ThreadLayout.clip("short one") == "short one")
        let exact = String(repeating: "a", count: 120)
        #expect(ThreadLayout.clip(exact) == exact)
        #expect(ThreadLayout.clip(String(repeating: "a", count: 121)) == String(repeating: "a", count: 120) + "…")
    }

    @Test func momentsCarryTheirClippedSentence() {
        let long = Array(repeating: "word", count: 60).joined(separator: " ")
        let moments = ThreadLayout.moments(in: [answer("\(long) [1:00].")])
        #expect(moments.first?.sentence.hasSuffix("…") == true)
    }
}
