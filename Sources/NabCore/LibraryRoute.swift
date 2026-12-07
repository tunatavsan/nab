import Foundation

/// Where the library window is. A thread is a set of items shown with its chat (`Conversation.id(for:)`).
public enum Route: Hashable, Sendable {
    case thread([String])
    case selection([String])
    case settings, welcome
}

/// How a page opens: not part of the route; it comes with the request to open and is used once.
public enum ThreadFocus: Equatable, Sendable {
    case answer
    case transcript(at: Double?)
}

/// The routes before the single timeline.
public enum LegacyRoute: Hashable, Sendable {
    case home
    case session([String])
    case video(String)
    case settings, welcome
}

/// A request to open the library: where, and on what.
public struct LibraryOpen: Equatable, Sendable {
    /// nil: bring the window forward and leave the page as it is.
    public let route: Route?
    public let focus: ThreadFocus?

    public init(route: Route?, focus: ThreadFocus? = nil) {
        self.route = route
        self.focus = focus
    }

    /// `home` opens the first thread of the list (`firstThread`, nil while the library is empty).
    public init(legacy: LegacyRoute, firstThread: [String]?) {
        switch legacy {
        case .home: self.init(route: firstThread.flatMap { $0.isEmpty ? nil : Route.thread($0) })
        case .video(let id): self.init(route: .thread([id]))
        case .session(let ids): self.init(route: .thread(ids))
        case .settings: self.init(route: .settings)
        case .welcome: self.init(route: .welcome)
        }
    }

    /// What `LibraryWindowController.show(select:chat:)` does: a chat, or several items, opens on the answer.
    public static func show(select ids: [String], chat: Bool = false) -> LibraryOpen {
        if chat || ids.count > 1 { return LibraryOpen(route: ids.isEmpty ? nil : .thread(ids), focus: .answer) }
        return LibraryOpen(route: ids.first.map { .thread([$0]) })
    }

    /// `nab://library`: `?id=<entry>` opens an item, `?session=current` the open session's chat (the first thread
    /// when no session is open); a bare link only brings the window forward. Nil for any other link.
    public static func link(_ url: URL, currentSession: [String], firstThread: [String]?) -> LibraryOpen? {
        guard url.scheme == "nab", url.host() == "library" else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let id = query.first(where: { $0.name == "id" })?.value { return show(select: [id]) }
        if query.contains(where: { $0.name == "session" && $0.value == "current" }) {
            if currentSession.isEmpty { return LibraryOpen(legacy: .home, firstThread: firstThread) }
            return show(select: currentSession, chat: true)
        }
        return LibraryOpen(route: nil)
    }
}
