import Foundation

/// What a source may ask of the browser tab that already shows one of its videos: run one of the source's own page
/// scripts there and hand back what it returned. The app supplies the runner; a process without one (the CLI) reads
/// only what needs no account.
public struct BrowserTabReader: Sendable {
    public enum Answer: Equatable, Sendable {
        /// What the page script returned.
        case value(String)
        /// No open tab shows the video.
        case noTab
        /// A tab shows it, but the browser does not run scripts sent by other apps.
        case scriptDenied
        case failed
    }

    public let run: @Sendable (_ videoID: String, _ javascript: String) async -> Answer

    public init(run: @escaping @Sendable (_ videoID: String, _ javascript: String) async -> Answer) {
        self.run = run
    }
}

/// The text both browser scripts are built from: which bundle ids may enter one, and how a video's tab is recognized.
enum BrowserScriptText {
    /// Letters, digits, dots and hyphens only.
    static func isBundleID(_ text: String) -> Bool {
        !text.isEmpty
            && text.utf8.allSatisfy {
                ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x2D
            }
    }

    /// The AppleScript test for "the tab whose address is in `u` shows this video". `videoID` must be checked first.
    static func showsVideo(_ videoID: String) -> String {
        "(u contains \"youtu.be/\(videoID)\") or ((u contains \"youtube.com/watch\") and (u contains \"v=\(videoID)\"))"
    }

    /// The lines that set `shown` to that test's answer. AppleScript compares text without regard to case unless
    /// told otherwise, and two video ids can differ by case alone.
    static func setShown(_ videoID: String) -> String {
        "considering case\nset shown to \(showsVideo(videoID))\nend considering"
    }
}

/// The AppleScript that runs a page script in the tab showing a video and returns its answer. Pure, so it can be
/// tested: only a validated id, a bundle id from Nab's own list and a page script that cannot leave its quotes ever
/// reach the source text. Unlike `BrowserSeekScript` it changes nothing: the tab and the browser stay where they are.
public enum BrowserTabScript {
    /// Printed by the script when the page script did not run.
    public enum Outcome: String, Sendable {
        case noTab = "no-tab"
        case scriptDenied = "script-denied"
        /// The tab did not answer in time, or closed while it was asked.
        case unanswered
    }

    /// Put before the page script's own answer, so no answer can read as an outcome.
    public static let answerPrefix = "answer:"

    public static func source(bundleID: String, family: BrowserFamily, videoID: String, javascript: String) -> String? {
        guard YouTubeID.isValid(videoID), BrowserScriptText.isBundleID(bundleID), isQuotable(javascript) else {
            return nil
        }
        let run = family == .safari ? "do JavaScript \"\(javascript)\" in t" : "execute t javascript \"\(javascript)\""
        return """
            with timeout of 6 seconds
            tell application id "\(bundleID)"
            repeat with w in windows
            repeat with t in tabs of w
            set u to ""
            try
            set u to (URL of t) as text
            end try
            \(BrowserScriptText.setShown(videoID))
            if shown then
            try
            set r to \(run)
            return "\(answerPrefix)" & r
            on error number n
            if n is -1712 or n is -1728 then return "\(Outcome.unanswered.rawValue)"
            return "\(Outcome.scriptDenied.rawValue)"
            end try
            end if
            end repeat
            end repeat
            return "\(Outcome.noTab.rawValue)"
            end tell
            end timeout
            """
    }

    /// Reads what the script printed; `nil` is a script that did not finish.
    public static func answer(from output: String?) -> BrowserTabReader.Answer {
        guard let output else { return .failed }
        if output.hasPrefix(answerPrefix) { return .value(String(output.dropFirst(answerPrefix.count))) }
        switch Outcome(rawValue: output) {
        case .noTab: return .noTab
        case .scriptDenied: return .scriptDenied
        case .unanswered, nil: return .failed
        }
    }

    /// A page script may sit between AppleScript's double quotes only if it holds none, no backslash and nothing
    /// but printable ASCII; page scripts are written with single quotes for that reason.
    static func isQuotable(_ javascript: String) -> Bool {
        !javascript.isEmpty
            && javascript.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F && $0 != "\"" && $0 != "\\" }
    }
}
