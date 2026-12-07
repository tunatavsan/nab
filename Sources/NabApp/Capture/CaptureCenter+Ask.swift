import Foundation
import NabCore

extension CaptureCenter {
    /// The ask shortcut: reads the browser's front tab and, when Nab reads that kind of link, nabs it like the nab
    /// shortcut does (session, library and rack) but without copying anything, and returns its entry id. Nil when
    /// there is no browser or the tab is not something Nab reads; the window then asks about the session instead.
    func nabFrontTabForAsk() async -> String? {
        let registry = registry
        show(.init(tone: .working, title: "Reading the front tab…", detail: ""), hold: true)
        switch await BrowserBridge.frontTab(accept: { registry.supports($0) }) {
        case .success(let tab):
            // A short link names its item only after one request.
            guard let url = await openedLink(tab.url), let match = registry.match(url) else { return nil }
            // A record already in the library opens as it is: no rack card, and its place in the list stays (A-23).
            // One that failed is nabbed again, which retries it.
            if let known = entry(match.entryID), known.phase != .failed {
                dismissToast()
                UIProbe.log("capture quiet=\(match.entryID)")
                return match.entryID
            }
            add(url, title: Self.cleanTitle(tab.title))
            return match.entryID
        case .failure(let error):
            switch error {
            case .notAllowed, .waitingForPermission, .scriptFailed:
                show(.init(tone: .failed, title: "Nothing to nab", detail: error.message))
            default: dismissToast()
            }
            return nil
        }
    }
}
