import Foundation
import NabCore
import Testing

@testable import NabYouTube

/// A browser tab that answers from a list, in order, and remembers the scripts it was sent.
private final class FakeTab: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [BrowserTabReader.Answer]
    private var sent: [String] = []
    private var asked: [String] = []
    init(_ answers: [BrowserTabReader.Answer]) { self.answers = answers }

    var scripts: [String] { lock.withLock { sent } }
    var videos: [String] { lock.withLock { asked } }
    var reader: BrowserTabReader {
        BrowserTabReader { [self] video, javascript in
            lock.withLock {
                sent.append(javascript)
                asked.append(video)
                return answers.isEmpty ? .failed : answers.removeFirst()
            }
        }
    }
}

@Suite("YouTube in the browser tab")
struct YouTubePageTests {
    private static let id = "dQw4w9WgXcQ"
    private static let job = YouTubePage.Script.Job(id: id, nonce: "TEST")!
    private static let refused = Player.Status(
        status: "UNPLAYABLE", reason: "This video is available to this channel's members on level: Plus.")
    private static let captions =
        #"{"events":[{"tStartMs":0,"dDurationMs":1500,"segs":[{"utf8":"Hello members"}]}]}"#

    /// What the page script hands back: the player's details with two caption tracks, the second in the spoken language.
    private static func player(
        id: String = id, status: String = #"{"status":"OK"}"#, tracks: Bool = true
    ) -> String {
        let list =
            tracks
            ? #"{"baseUrl":"","languageCode":"ar","name":{"simpleText":"Arabic"}},{"baseUrl":"","languageCode":"en","kind":"asr","name":{"simpleText":"English (auto-generated)"}}"#
            : ""
        return
            #"{"playabilityStatus":\#(status),"videoDetails":{"videoId":"\#(id)","title":"Members stream","lengthSeconds":"120","channelId":"UC123","shortDescription":"For members.","author":"Channel","viewCount":"42","keywords":["a"]},"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[\#(list)],"audioTracks":[{"audioTrackId":"en.4"}],"defaultAudioTrackIndex":0}},"streamingData":{"adaptiveFormats":[]}}"#
    }

    private static func read(_ tab: FakeTab) async throws -> Capture {
        try await YouTubePage(tab: tab.reader, pause: .zero, patience: .milliseconds(200), nonce: { "TEST" })
            .capture(id: id, refused: refused)
    }

    private static func failure(_ tab: FakeTab) async -> String {
        do {
            _ = try await read(tab)
            return ""
        } catch {
            return error.localizedDescription
        }
    }

    @Test func everyPageScriptFitsInABrowserScript() throws {
        // An id may hold a hyphen and an underscore; the job's name carries it into the script.
        let marked = try #require(YouTubePage.Script.Job(id: "a-b_c-d_e-f", nonce: "TEST"))
        for job in [Self.job, marked] {
            let scripts = [
                YouTubePage.Script.player, YouTubePage.Script.captions(job, track: 3), YouTubePage.Script.poll(job),
            ]
            for script in scripts {
                #expect(
                    BrowserTabScript.source(
                        bundleID: "net.imput.helium", family: .chromium, videoID: job.id, javascript: script) != nil)
            }
        }
        #expect(YouTubePage.Script.captions(Self.job, track: 3).contains("captionTracks[3]"))
        #expect(YouTubePage.Script.captions(Self.job, track: -7).contains("captionTracks[0]"))
    }

    @Test func aJobIsNamedOnlyByAVideoIdAndLettersAndDigits() {
        #expect(Self.job.key == "__nab_\(Self.id)_TEST")
        #expect(YouTubePage.Script.Job(id: "not an id", nonce: "TEST") == nil)
        for nonce in ["", "a'b", "a-b", "a b", "caf\u{E9}", "a\\b"] {
            #expect(YouTubePage.Script.Job(id: Self.id, nonce: nonce) == nil, "\(nonce)")
        }
    }

    /// The tab is found again for every script, so the captions must be tied to the video and to this read: the
    /// page answers only while its player holds the job's video, and under a name no other read uses.
    @Test func theCaptionsAreTiedToTheVideoAndToTheRead() async throws {
        let script = YouTubePage.Script.captions(Self.job, track: 0)
        #expect(script.contains("var id='\(Self.id)'"))
        #expect(script.contains("if(r.videoDetails.videoId!==id||!track||!track.baseUrl){done({error:'page'})"))
        #expect(script.contains("n.indexOf('v='+id)>=0"))
        #expect(script.contains("var K='\(Self.job.key)'"))
        #expect(YouTubePage.Script.poll(Self.job).contains("window['\(Self.job.key)']"))
        #expect(!YouTubePage.Script.poll(Self.job).contains("__nabCaptions"))

        var started: [String] = []
        for _ in 0..<2 {
            let tab = FakeTab([.value(Self.player()), .value("started"), .value(Self.captions)])
            _ = try await YouTubePage(tab: tab.reader, pause: .zero, patience: .milliseconds(200))
                .capture(id: Self.id, refused: Self.refused)
            started.append(tab.scripts[1])
        }
        #expect(started[0] != started[1])
    }

    @Test func aPageThatMovedOnOrIsBusyHandsOverNothing() async {
        for failure in ["page", "busy", "fetch"] {
            let tab = FakeTab([.value(Self.player()), .value("started"), .value(#"{"error":"\#(failure)"}"#)])
            #expect(await Self.failure(tab).contains("captions"), "\(failure)")
        }
    }

    @Test func aVideoYouTubeRefusedIsReadFromItsTab() async throws {
        let tab = FakeTab([.value(Self.player()), .value("started"), .value("running"), .value(Self.captions)])
        let capture = try await Self.read(tab)
        #expect(capture.sourceID == Self.id)
        #expect(capture.title == "Members stream")
        #expect(capture.author == "Channel")
        #expect(capture.duration == 120)
        #expect(capture.transcript?.languageCode == "en")
        #expect(capture.transcript?.isGenerated == true)
        #expect(capture.transcript?.languageName == "English")
        #expect(capture.transcript?.segments == [Segment(start: 0, duration: 1.5, text: "Hello members")])
        #expect(tab.scripts.count == 4)
        #expect(tab.scripts[1] == YouTubePage.Script.captions(Self.job, track: 1))
        #expect(tab.scripts[2] == YouTubePage.Script.poll(Self.job))
        #expect(tab.videos == Array(repeating: Self.id, count: 4))
    }

    @Test func withoutATabItSaysWhyAndWhatToDo() async {
        let message = await Self.failure(FakeTab([.noTab]))
        #expect(message.hasPrefix("Open it in your browser"))
        #expect(message.hasSuffix(Self.refused.reason!))
    }

    @Test func aBrowserThatRefusesScriptsIsNamedAsTheReason() async {
        let message = await Self.failure(FakeTab([.scriptDenied]))
        #expect(message.hasPrefix("Turn on Allow JavaScript from Apple Events"))
        #expect(message.hasSuffix(Self.refused.reason!))
    }

    @Test func aTabStillOnAnotherVideoIsNotRead() async {
        let tab = FakeTab([.value(Self.player(id: "aaaaaaaaaaa")), .value("started")])
        #expect(await Self.failure(tab).hasPrefix("Still loading"))
        #expect(tab.scripts.count == 1)
        #expect(await Self.failure(FakeTab([.value("{}")])).hasPrefix("Still loading"))
        let other = #"{"status":"UNPLAYABLE","reason":"Another video's refusal."}"#
        let refusing = FakeTab([.value(Self.player(id: "aaaaaaaaaaa", status: other))])
        #expect(await Self.failure(refusing).hasPrefix("Still loading"))
    }

    @Test func theBrowsersOwnRefusalIsWhatThePersonReads() async {
        let status = #"{"status":"UNPLAYABLE","reason":"Join this channel to get access to members-only content."}"#
        let tab = FakeTab([.value(Self.player(status: status)), .value("started")])
        #expect(await Self.failure(tab) == "Join this channel to get access to members-only content.")
        #expect(tab.scripts.count == 1)
    }

    @Test func aPlayerThatHasNotStartedIsNamed() async {
        let tab = FakeTab([.value(Self.player()), .value("started"), .value(#"{"error":"idle"}"#)])
        #expect(await Self.failure(tab).hasPrefix("Let it play"))
    }

    @Test func captionsThatNeverArriveEndTheWait() async {
        let tab = FakeTab([.value(Self.player()), .value("started")] + Array(repeating: .value("running"), count: 500))
        #expect(await Self.failure(tab).contains("captions"))
        let closed = FakeTab([.value(Self.player()), .value("started"), .noTab])
        #expect(await Self.failure(closed).contains("captions"))
    }

    @Test func aVideoWithoutCaptionsIsStillRead() async throws {
        let tab = FakeTab([.value(Self.player(tracks: false))])
        let capture = try await Self.read(tab)
        #expect(capture.title == "Members stream")
        #expect(capture.transcript == nil)
        #expect(tab.scripts.count == 1)
    }

    @Test func onlyRefusalsAnAccountCanLiftAskTheBrowser() {
        for status in ["LOGIN_REQUIRED", "UNPLAYABLE", "AGE_VERIFICATION_REQUIRED", "CONTENT_CHECK_REQUIRED"] {
            #expect(YouTubeSource.viewerMayPlay(status), "\(status)")
        }
        for status in ["OK", "ERROR", "LIVE_STREAM_OFFLINE", ""] {
            #expect(!YouTubeSource.viewerMayPlay(status), "\(status)")
        }
    }

    @Test func aRefusedFetchGoesToTheTabAndAMissingVideoDoesNot() async throws {
        let refusal = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Members only."}}"#
        let (session, _) = PinterestStub.session { _ in .init(status: 200, body: Data(refusal.utf8)) }
        let tab = FakeTab([.value(Self.player(tracks: false))])
        let link = URL(string: "https://www.youtube.com/watch?v=\(Self.id)")!
        let capture = try await YouTubeSource(session: session, tab: tab.reader).fetch(link)
        #expect(capture.title == "Members stream")

        await #expect(throws: NabError.self) { try await YouTubeSource(session: session).fetch(link) }

        let missing = #"{"playabilityStatus":{"status":"ERROR","reason":"This video is unavailable"}}"#
        let (gone, _) = PinterestStub.session { _ in .init(status: 200, body: Data(missing.utf8)) }
        let untouched = FakeTab([.value(Self.player())])
        await #expect(throws: NabError.self) {
            try await YouTubeSource(session: gone, tab: untouched.reader).fetch(link)
        }
        #expect(untouched.scripts.isEmpty)
    }
}
