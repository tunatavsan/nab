import Foundation

/// A piece of text, flagged when it matches the query; the palette draws matches in lime.
public struct HighlightPart: Hashable, Sendable {
    public let text: String
    public let isMatch: Bool
    public init(text: String, isMatch: Bool) {
        self.text = text
        self.isMatch = isMatch
    }
}

public struct VideoHit: Identifiable, Hashable, Sendable {
    public var id: String { entryID }
    public let entryID: String
    public let title: [HighlightPart]
    public let author: String?
}

public struct ChatHit: Identifiable, Hashable, Sendable {
    public var id: String { chat.id }
    public let chat: ChatPreview
    public let title: [HighlightPart]
    /// Where an answer of the chat matched: a stretch of it around the first match; nil for a title match.
    public let passage: [HighlightPart]?
}

/// The three result groups a palette can open in full.
public enum SearchGroup: Hashable, Sendable {
    case videos, chats, transcripts
}

public struct TranscriptHit: Identifiable, Hashable, Sendable {
    public var id: String { "\(entryID)@\(seconds.wholeSeconds)" }
    public let entryID: String
    public let seconds: TimeInterval
    public let snippet: [HighlightPart]
    public let videoTitle: String
}

public struct SearchResults: Hashable, Sendable {
    public var videos: [VideoHit] = []
    public var chats: [ChatHit] = []
    public var transcripts: [TranscriptHit] = []
    /// Matching transcript lines before the limits, for "In transcripts · 14 lines".
    public var transcriptTotal = 0
    /// Matching videos and chats before the limits, for "Show all N".
    public var videoTotal = 0
    public var chatTotal = 0
    public func total(of group: SearchGroup) -> Int {
        switch group {
        case .videos: videoTotal
        case .chats: chatTotal
        case .transcripts: transcriptTotal
        }
    }
    public func shown(of group: SearchGroup) -> Int {
        switch group {
        case .videos: videos.count
        case .chats: chats.count
        case .transcripts: transcripts.count
        }
    }
    /// "Show all 47" when a group has more than it lists; nil when everything is shown.
    public func showAllLabel(_ group: SearchGroup) -> String? {
        let total = total(of: group)
        return total > shown(of: group) ? "Show all \(total)" : nil
    }
    public var isEmpty: Bool { videos.isEmpty && chats.isEmpty && transcripts.isEmpty }
    public init() {}
}

public enum LibrarySearch {
    public static let maxVideos = 6
    public static let maxChats = 4
    public static let maxPerVideo = 3
    public static let maxTranscriptHits = 12
    /// Lines closer than this in one video count as one hit.
    public static let hitGap: TimeInterval = 10

    /// Words of a query; every word must appear for something to match.
    public static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func matches(_ text: String, terms: [String]) -> Bool {
        !terms.isEmpty && terms.allSatisfy { text.range(of: $0, options: options) != nil }
    }

    /// Splits `text` so that every occurrence of a term is a match part, in order and without overlap.
    public static func highlight(_ text: String, terms: [String]) -> [HighlightPart] {
        var ranges: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var from = text.startIndex
            while from < text.endIndex, let r = text.range(of: term, options: options, range: from..<text.endIndex) {
                ranges.append(r)
                from = r.upperBound
            }
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for r in ranges {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        var parts: [HighlightPart] = []
        var cursor = text.startIndex
        for r in merged {
            if cursor < r.lowerBound {
                parts.append(HighlightPart(text: String(text[cursor..<r.lowerBound]), isMatch: false))
            }
            parts.append(HighlightPart(text: String(text[r]), isMatch: true))
            cursor = r.upperBound
        }
        if cursor < text.endIndex { parts.append(HighlightPart(text: String(text[cursor...]), isMatch: false)) }
        return parts
    }

    /// Searches video titles and authors, chat titles and transcript lines. `entries` and `chats` are newest
    /// first and keep that order within each group; a title match ranks above an author-only match. An empty
    /// query returns the most recent videos and chats.
    public static func search(_ query: String, entries: [Entry], chats: [Conversation]) -> SearchResults {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let previews = chats.filter { !$0.messages.isEmpty }.map { chat in
            ChatPreview(chat, titleOf: { byID[$0]?.title })
        }
        return search(query, entries: entries, previews: previews)
    }

    /// A stretch of `text` around its first match, cut at word edges, with the matches marked; "…" shows a cut.
    public static func passage(in text: String, terms: [String], radius: Int = 60) -> [HighlightPart] {
        let first = terms.compactMap { text.range(of: $0, options: options)?.lowerBound }.min()
        guard let first else { return highlight(String(text.prefix(radius * 2)), terms: terms) }
        let at = text.distance(from: text.startIndex, to: first)
        var start = text.index(first, offsetBy: -min(radius, at))
        if start > text.startIndex, let space = text[start..<first].firstIndex(of: " ") {
            start = text.index(after: space)
        }
        let room = text.distance(from: first, to: text.endIndex)
        var end = text.index(first, offsetBy: min(radius * 2, room))
        if end < text.endIndex, let space = text[first..<end].lastIndex(of: " "), space > first { end = space }
        var parts = highlight(String(text[start..<end]), terms: terms)
        if start > text.startIndex { parts.insert(HighlightPart(text: "…", isMatch: false), at: 0) }
        if end < text.endIndex { parts.append(HighlightPart(text: "…", isMatch: false)) }
        return parts
    }

    /// Same, over previews that are already built (see `ChatPreviewCache`). Everything it takes is a value, so it
    /// can run off the main thread; a cancelled task stops it between videos and returns what it has. A group in
    /// `expanded` lists every match instead of the first few.
    public static func search(
        _ query: String, entries: [Entry], previews: [ChatPreview], expanded: Set<SearchGroup> = []
    ) -> SearchResults {
        let words = terms(query)
        var result = SearchResults()
        let videoLimit = expanded.contains(.videos) ? Int.max : maxVideos
        let chatLimit = expanded.contains(.chats) ? Int.max : maxChats
        guard !words.isEmpty else {
            result.videoTotal = entries.count
            result.chatTotal = previews.count
            result.videos = entries.prefix(videoLimit).map {
                VideoHit(
                    entryID: $0.id, title: [HighlightPart(text: $0.title, isMatch: false)], author: $0.capture?.author)
            }
            result.chats = previews.prefix(chatLimit).map {
                ChatHit(chat: $0, title: [HighlightPart(text: $0.title, isMatch: false)], passage: nil)
            }
            return result
        }
        var byTitle: [VideoHit] = []
        var byAuthor: [VideoHit] = []
        var bySummary: [VideoHit] = []
        for entry in entries {
            let author = entry.capture?.author
            if matches(entry.title, terms: words) {
                byTitle.append(VideoHit(entryID: entry.id, title: highlight(entry.title, terms: words), author: author))
            } else if let author, matches(author, terms: words) {
                byAuthor.append(
                    VideoHit(
                        entryID: entry.id, title: [HighlightPart(text: entry.title, isMatch: false)], author: author))
            } else if let summary = entry.capture?.summary, matches(summary, terms: words) {
                // A pin's description: how a photo or a clip with no transcript is found by what it is about.
                bySummary.append(
                    VideoHit(
                        entryID: entry.id, title: [HighlightPart(text: entry.title, isMatch: false)], author: author))
            }
        }
        let allVideos = byTitle + byAuthor + bySummary
        result.videoTotal = allVideos.count
        result.videos = Array(allVideos.prefix(videoLimit))
        var byChatTitle: [ChatHit] = []
        var byAnswer: [ChatHit] = []
        for preview in previews {
            if matches(preview.title, terms: words) {
                byChatTitle.append(ChatHit(chat: preview, title: highlight(preview.title, terms: words), passage: nil))
            } else if let answer = preview.answers.last(where: { matches($0, terms: words) }) {
                byAnswer.append(
                    ChatHit(
                        chat: preview, title: [HighlightPart(text: preview.title, isMatch: false)],
                        passage: passage(in: answer, terms: words)))
            }
        }
        let allChats = byChatTitle + byAnswer
        result.chatTotal = allChats.count
        result.chats = Array(allChats.prefix(chatLimit))
        var hits: [TranscriptHit] = []
        for entry in entries {
            if Task.isCancelled { break }
            guard let segments = entry.capture?.transcript?.segments else { continue }
            var last: TimeInterval?
            for segment in segments where matches(segment.text, terms: words) {
                if let previous = last, segment.start - previous < hitGap { continue }
                last = segment.start
                result.transcriptTotal += 1
                let kept = hits.filter { $0.entryID == entry.id }.count
                guard expanded.contains(.transcripts) || (kept < maxPerVideo && hits.count < maxTranscriptHits)
                else { continue }
                let text = segment.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                hits.append(
                    TranscriptHit(
                        entryID: entry.id, seconds: segment.start, snippet: highlight(text, terms: words),
                        videoTitle: entry.title))
            }
        }
        result.transcripts = hits
        return result
    }
}
