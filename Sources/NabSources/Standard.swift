import NabCore
import NabPinterest
import NabYouTube

extension SourceRegistry {
    /// Every source Nab reads, in the order a link is tried. A new source is a new target and one line here; the
    /// app, the CLI, the library and the context pack pick it up from this list.
    public static let standard = standard(tab: nil)

    /// The same list for a process that can reach the browser: `tab` lets a source read an item in the tab that
    /// already shows it, when the source gives that item only to a signed-in viewer.
    public static func standard(tab: BrowserTabReader?) -> SourceRegistry {
        SourceRegistry([
            YouTubeSource(tab: tab),
            PinterestSource(),
        ])
    }
}
