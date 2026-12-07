import Foundation
import Testing

@testable import NabCore

@Suite struct RackTextTests {
    @Test func hintsListEveryShortcutByDefault() {
        let hints = RackText.hints(map: ShortcutMap(), unavailable: [])
        #expect(hints.map(\.action) == [.copySession, .summarize, .newSession])
    }

    @Test func hintsOmitRefusedAndClearedShortcuts() {
        var map = ShortcutMap()
        #expect(RackText.hints(map: map, unavailable: [.summarize]).map(\.action) == [.copySession, .newSession])
        map.set(nil, for: .newSession)
        #expect(RackText.hints(map: map, unavailable: [.summarize]).map(\.action) == [.copySession])
        #expect(RackText.hints(map: map, unavailable: [.copySession, .summarize]).isEmpty)
    }

    @Test func headerCountsByKind() {
        #expect(RackText.header(Tally(videos: 1)) == "Session · 1 video")
        #expect(RackText.header(Tally(videos: 2, photos: 1)) == "Session · 2 videos and 1 photo")
        #expect(RackText.header(Tally(photos: 3)) == "Session · 3 photos")
    }

    @Test func tokensRoundToThousands() {
        #expect(RackText.tokens(13_400) == "~13k tokens")
        #expect(RackText.tokens(1_240) == "~1.2k tokens")
        #expect(RackText.tokens(800) == "~800 tokens")
    }

    @Test func detailJoinsLanguageAndTokens() {
        #expect(RackText.detail(language: "Turkish", tokens: 13_000) == "Turkish · ~13k tokens")
        #expect(RackText.detail(language: nil, tokens: 2_000) == "~2.0k tokens")
        #expect(RackText.detail(language: "English", tokens: nil) == "English")
        #expect(RackText.detail(language: nil, tokens: nil) == "")
    }

    @Test func clipboardTitleDependsOnAutoCopy() {
        #expect(RackText.clipboardTitle(copied: true) == "On clipboard · ⌘V into any AI")
        #expect(RackText.clipboardTitle(copied: false) == "Ready")
    }

    @Test func tokensRoundTheSameAtEveryEdge() {
        #expect(RackText.tokens(0) == "~0 tokens")
        #expect(RackText.tokens(999) == "~999 tokens")
        #expect(RackText.tokens(1_000) == "~1.0k tokens")
        #expect(RackText.tokens(9_949) == "~9.9k tokens")
        // Rounds up to ten thousand without printing "10.0k".
        #expect(RackText.tokens(9_950) == "~10k tokens")
        #expect(RackText.tokens(66_148) == "~66k tokens")
        #expect(RackText.tokens(1_234_567) == "~1,235k tokens")
    }

    @Test func oneItemHasOneTokenFigureEverywhere() {
        let capture = PackGolden.captures[0]
        let count = ContextPack.estimatedTokens(of: capture)
        #expect(count == ContextPack.estimatedTokens(ContextPack.render([capture])))
        #expect(count > 0)
        // The line under a card, the page chip and the copy hint all print this one string.
        #expect(RackText.detail(language: nil, tokens: count) == RackText.tokens(count))
    }

    @Test func aTokenEstimateIsComputedOncePerVersionOfARecord() {
        let cache = TokenEstimates()
        var calls = 0
        var capture = PackGolden.captures[0]
        func ask() -> Int {
            cache.tokens(for: capture) {
                calls += 1
                return ContextPack.estimatedTokens(of: $0)
            }
        }
        let first = ask()
        #expect(ask() == first && calls == 1)
        capture.aiSummary = (capture.aiSummary ?? "") + " and a longer answer than before"
        let second = ask()
        #expect(calls == 2 && second > first)
        #expect(cache.tokens(for: capture) == ContextPack.estimatedTokens(of: capture))
        // Another record has its own entry.
        let other = PackGolden.captures[1]
        #expect(cache.tokens(for: other) == ContextPack.estimatedTokens(of: other))
        #expect(ask() == second && calls == 2)
    }

    @Test func cardLabelsSayTheAction() {
        #expect(RackText.openLabel(title: "Talk") == "Open Talk in the library")
        #expect(RackText.dismissLabel(title: "Talk") == "Dismiss Talk")
        #expect(RackText.sessionLabel(Tally(videos: 2)) == "Open the session, 2 videos")
    }

    @Test func aBadgeShrinksWithItsThumbnail() {
        let small = ThumbBadge.metrics(forWidth: 72)
        let large = ThumbBadge.metrics(forWidth: 160)
        #expect(small.compact && !large.compact)
        #expect(small.inset < large.inset && small.horizontal < large.horizontal)
        // The gap to the corner stays a small share of the picture at both sizes.
        #expect(small.inset <= 72 / 16)
        #expect(large.inset <= 160 / 16)
        #expect(ThumbBadge.metrics(forWidth: ThumbBadge.compactBelow - 1).compact)
        #expect(!ThumbBadge.metrics(forWidth: ThumbBadge.compactBelow).compact)
    }

    @Test func earlierTodayCountsOnlyTodaysEntriesOutsideTheSession() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func entry(_ id: String, at date: Date, inTray: Bool) -> Entry {
            Entry(id: id, url: URL(string: "https://example.com/\(id)")!, addedAt: date, inTray: inTray)
        }
        let entries = [
            entry("a", at: now, inTray: true),
            entry("b", at: now.addingTimeInterval(-60), inTray: false),
            entry("c", at: now.addingTimeInterval(-86_400 * 2), inTray: false),
        ]
        #expect(RackText.earlierTodayCount(entries, now: now, calendar: calendar) == 1)
        #expect(RackText.earlierTodayEntries(entries, now: now, calendar: calendar).map(\.id) == ["b"])
    }

    @Test func earlierTodayNamesTheKinds() {
        #expect(RackText.earlierToday(Tally(videos: 1)) == "Earlier today · 1 video")
        #expect(RackText.earlierToday(Tally(videos: 2, photos: 2)) == "Earlier today · 2 videos and 2 photos")
    }

    @Test func stackSubtitleFollowsTheClipboard() {
        #expect(RackText.stackSubtitle(copied: true) == "Latest one is on your clipboard")
        #expect(RackText.stackSubtitle(copied: false) == "Copy all puts them on your clipboard")
    }

    @Test func aRecordWithNeitherMediaNorTranscriptIsAnItem() {
        let bare = Capture(source: .youtube, sourceID: "a", url: URL(string: "https://example.com/a")!, title: "A")
        var spoken = bare
        spoken.transcript = Transcript(
            languageCode: "en", languageName: "English", isGenerated: false,
            segments: [Segment(start: 0, duration: 1, text: "hi")])
        #expect(Tally(captures: [bare]) == Tally(items: 1))
        #expect(Tally(captures: [bare, spoken]) == Tally(videos: 1, items: 1))
        var entry = Entry(id: "youtube:a", url: bare.url)
        entry.capture = bare
        #expect(Tally([entry]) == Tally(items: 1))
    }
}
