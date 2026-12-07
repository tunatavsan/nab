import Foundation

/// Turns captures into one block of text an AI model reads well: XML tags mark where each source
/// starts and ends, Markdown carries the structure inside, and every passage keeps its timecode so
/// answers can cite a moment.
public enum ContextPack {
    public static func render(_ captures: [Capture], capturedAt: Date = .now) -> String {
        render(
            numbered: captures.enumerated().map { (number: $0.offset + 1, capture: $0.element) },
            capturedAt: capturedAt)
    }

    /// The same pack with each video under the number it has in its chat. A video that cannot be read leaves its
    /// number unused, so the others keep theirs; the index shows whenever a number is not simply 1.
    public static func render(numbered captures: [(number: Int, capture: Capture)], capturedAt: Date = .now) -> String {
        var out = "<nab_context sources=\"\(captures.count)\" packed=\"\(isoDay(capturedAt))\">\n"
        if captures.count > 1 || captures.contains(where: { $0.number != 1 }) {
            out += "Index:\n"
            for (number, c) in captures {
                out +=
                    "\(number). \(inert(c.title))\(c.author.map { " — \(inert($0))" } ?? "")\(c.duration.map { " (\(Timecode.string($0)))" } ?? "")\n"
            }
            out += "\n"
        }
        out += captures.map { source($0.capture) }.joined(separator: "\n")
        out += "</nab_context>\n"
        return out
    }

    public static func source(_ c: Capture) -> String {
        var out = "<source type=\"\(c.source.rawValue)\" id=\"\(c.sourceID)\" url=\"\(c.url.absoluteString)\">\n"
        out += "# \(inert(c.title))\n\n"
        if let cover = c.thumbnailURL { out += "![Cover](\(cover.absoluteString))\n\n" }
        var facts: [String] = []
        if let author = c.author { facts.append("\(c.isMedia ? "By" : "Channel"): \(inert(author))") }
        if let duration = c.duration { facts.append("Duration: \(Timecode.string(duration))") }
        if let views = c.viewCount { facts.append("Views: \(views.formatted())") }
        if let t = c.transcript {
            facts.append("Transcript: \(t.languageName ?? t.languageCode)\(t.isGenerated ? ", auto-generated" : "")")
        } else if c.isMedia {
            facts.append("Media: \(RackText.count(Tally(c.media)))")
        } else {
            facts.append("Transcript: none available")
        }
        out += facts.map { "- \($0)" }.joined(separator: "\n") + "\n"
        if c.isMedia {
            // Each file by the name the user has it under, else where the source keeps it. Never a full path: the
            // pack goes to an AI service, and the path would name the user's folders.
            out += "\n## Media\n"
            let lines = c.media.map { media in
                "- \(RackText.mediaLine(media)) · \(inert(media.savedURL?.lastPathComponent ?? media.url.absoluteString))"
            }
            out += lines.joined(separator: "\n") + "\n"
        }

        if let ai = c.aiSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !ai.isEmpty {
            out += "\n## Summary\(c.aiModel.map { " (by \(inert($0)))" } ?? "")\n\(inert(ai))\n"
        }
        if !c.chapters.isEmpty {
            out += "\n## Chapters\n"
            out += c.chapters.map { "[\(Timecode.string($0.start))] \(inert($0.title))" }.joined(separator: "\n") + "\n"
        }
        if let summary = c.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            out += "\n## Description\n\(inert(summary))\n"
        }
        if let transcript = c.transcript {
            out += "\n## Transcript\n"
            var lastChapter: String?
            for p in transcript.paragraphs(chapters: c.chapters) {
                if let chapter = p.chapter, chapter != lastChapter {
                    out += "\n### \(inert(chapter))\n"
                    lastChapter = chapter
                }
                out += "[\(Timecode.string(p.start))] \(inert(p.text))\n"
            }
        }
        out += "</source>\n"
        return out
    }

    /// Text that comes from a video (title, description, captions, an earlier answer) cannot open or close the
    /// tags that frame it, so it cannot pose as another source or end the pack early.
    static func inert(_ text: String) -> String {
        text.replacing(#/<(/?)(source|nab_context)\b/#.ignoresCase()) { "&lt;\($0.output.1)\($0.output.2)" }
    }

    /// The one token estimate: a quarter of the bytes. Models differ, so it is labelled as an estimate wherever shown
    /// (`RackText.tokens` is the one way to print it).
    public static func estimatedTokens(_ text: String) -> Int { text.utf8.count / 4 }

    /// The estimate for one record as it is copied or sent: its own pack. A card, a page and a copy of the same item
    /// therefore give the same number. Walks the whole transcript, so a view keeps the result instead of asking per frame.
    public static func estimatedTokens(of capture: Capture) -> Int { estimatedTokens(render([capture])) }

    private static func isoDay(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }
}

/// Token estimates kept per record, so a card or a page that draws again does not walk a four-hour transcript again.
/// A record's estimate is asked again only when something the pack prints about it changed.
public final class TokenEstimates: @unchecked Sendable {
    public static let shared = TokenEstimates()

    /// What the pack prints, cheaply told: sizes, not contents. A capture is rewritten whole, never edited in place
    /// to the same sizes, so a changed pack always changes one of these.
    struct Version: Hashable {
        let title: Int
        let summary: Int
        let aiSummary: Int
        let chapters: Int
        let segments: Int
        let media: Int
        let languageCode: String?

        init(_ capture: Capture) {
            title = capture.title.utf8.count
            summary = capture.summary?.utf8.count ?? -1
            aiSummary = capture.aiSummary?.utf8.count ?? -1
            chapters = capture.chapters.count
            segments = capture.transcript?.segments.count ?? -1
            media = capture.media.count
            languageCode = capture.transcript?.languageCode
        }
    }

    private let lock = NSLock()
    private var stored: [String: (version: Version, tokens: Int)] = [:]

    public init() {}

    /// The estimate for `capture`'s own pack (`ContextPack.estimatedTokens(of:)`), computed once per version.
    public func tokens(for capture: Capture) -> Int { tokens(for: capture, compute: ContextPack.estimatedTokens(of:)) }

    func tokens(for capture: Capture, compute: (Capture) -> Int) -> Int {
        let version = Version(capture)
        let key = "\(capture.source.rawValue):\(capture.sourceID)"
        lock.lock()
        if let hit = stored[key], hit.version == version {
            lock.unlock()
            return hit.tokens
        }
        lock.unlock()
        let value = compute(capture)
        lock.lock()
        stored[key] = (version, value)
        lock.unlock()
        return value
    }
}
