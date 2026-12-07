import AppKit
import NabCore

/// Runs a source's page script in the browser tab that shows a video, on BrowserBridge's serial AppleScript queue.
/// It reads tab addresses and, in the tab whose address holds the video's id, runs the script and takes its answer.
/// It never raises the tab or the browser. Nothing here runs unless YouTube refused a video to a request without an
/// account (`YouTubeSource`).
enum BrowserTab {
    static let reader = BrowserTabReader { videoID, javascript in await run(videoID: videoID, javascript: javascript) }

    /// Scripted runs (`NAB_FRONT_TAB` in debug builds, `NAB_PLAYER_PROBE=1`) never reach a real browser.
    private static let simulation: Bool = {
        let environment = ProcessInfo.processInfo.environment
        #if DEBUG
            if environment["NAB_FRONT_TAB"] != nil { return true }
        #endif
        return environment["NAB_PLAYER_PROBE"] == "1"
    }()

    /// Asks every running supported browser and stops at the first whose tab answers. A browser that has the tab but
    /// refuses scripts does not end the search: the same video may be open in another that allows them.
    static func run(videoID: String, javascript: String) async -> BrowserTabReader.Answer {
        guard !simulation else { return .noTab }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var answer = BrowserTabReader.Answer.noTab
        for browser in BrowserBridge.browsers where running.contains(browser.id) {
            guard
                let source = BrowserTabScript.source(
                    bundleID: browser.id, family: browser.family, videoID: videoID, javascript: javascript)
            else { return .failed }
            switch BrowserTabScript.answer(from: await BrowserBridge.execute(source)) {
            case .value(let text): return .value(text)
            case .scriptDenied: answer = .scriptDenied
            case .failed: if answer == .noTab { answer = .failed }
            case .noTab: continue
            }
        }
        return answer
    }
}
