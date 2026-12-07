import Foundation

public struct ChatMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public let id: UUID
    public var role: Role
    public var text: String
    public var date: Date
    /// The model that wrote an assistant message.
    public var model: String?
    /// A user turn that asked for the summary; shown as a label, not as the long instruction.
    public var isSummaryRequest: Bool
    /// An assistant turn that ended in an error; its text is the error.
    public var failed: Bool
    /// An assistant turn that did not finish: stopped by the user, or cut off when Nab quit while it was written.
    /// Optional and absent when false, so older files open and older versions open newer files (K6).
    public var stopped: Bool?

    public init(role: Role, text: String, model: String? = nil, isSummaryRequest: Bool = false, failed: Bool = false) {
        id = UUID()
        self.role = role
        self.text = text
        date = .now
        self.model = model
        self.isSummaryRequest = isSummaryRequest
        self.failed = failed
    }
}

/// A transcript moment an answer cites: `[12:40]`, or `[2 12:40]` for the second of several videos.
public struct Citation: Hashable, Sendable {
    public static let scheme = "nab-cite"

    /// 1-based position in the chat's videos; nil when the chat has one.
    public var video: Int?
    public var seconds: TimeInterval

    public init(video: Int?, seconds: TimeInterval) {
        self.video = video
        self.seconds = seconds
    }

    /// The longest moment a link may name; nothing nabbed is longer, and anything above is a forged link.
    public static let maxSeconds: TimeInterval = 86_400

    /// The highest video position a link may name; a chat holds a handful of videos, and anything above is forged.
    public static let maxVideo = 999

    public init?(url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.scheme == Self.scheme, parts.count == 2, let video = Int(parts[0]),
            (0...Self.maxVideo).contains(video),
            let seconds = Double(parts[1]), seconds.isFinite, (0...Self.maxSeconds).contains(seconds)
        else { return nil }
        self.video = video == 0 ? nil : video
        self.seconds = seconds
    }

    public var url: URL { URL(string: "\(Self.scheme)://t/\(video ?? 0)/\(seconds.wholeSeconds)")! }

    public static func seconds(_ timecode: Substring) -> TimeInterval? {
        let parts = timecode.split(separator: ":").compactMap { Int($0) }
        guard (2...3).contains(parts.count) else { return nil }
        return TimeInterval(parts.reduce(0) { $0 * 60 + $1 })
    }

    /// Rewrites bracketed timecodes as Markdown links before parsing. Ranges ("[3:10–4:02]") link to their start.
    public static func link(_ text: String) -> String {
        text.replacing(
            /\[(?:(\d{1,2})\s*[·,]?\s+)?(\d{1,2}(?::\d{2}){1,2})((?:\s*[–—-]\s*\d{1,2}(?::\d{2}){1,2})?)\](?!\()/
        ) { match in
            guard let seconds = seconds(match.output.2) else { return String(match.output.0) }
            let video = match.output.1.flatMap { Int($0) }
            let label = (video.map { "\($0) · " } ?? "") + match.output.2 + match.output.3
            return "[\(label)](\(Citation(video: video, seconds: seconds).url.absoluteString))"
        }
    }
}

/// A chat about a fixed set of library entries: one video, or several packed together.
public struct Conversation: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var entryIDs: [String]
    public var messages: [ChatMessage]
    public var updatedAt: Date

    public init(entryIDs: [String]) {
        self.entryIDs = entryIDs
        id = Conversation.id(for: entryIDs)
        messages = []
        updatedAt = .now
    }

    /// Same entries, same chat, whatever order they were selected in.
    public static func id(for entryIDs: [String]) -> String {
        entryIDs.count == 1 ? entryIDs[0] : "pack:" + entryIDs.sorted().joined(separator: "+")
    }

    /// The ids of the chats left with no video once the `removed` entries are gone. A chat about several videos
    /// stays while any of them is still in the library (`remaining`), so deleting one video never deletes it.
    public static func ids(
        about removed: Set<String>, keeping remaining: Set<String>, in conversations: some Sequence<Conversation>
    ) -> [String] {
        conversations.filter { !removed.isDisjoint(with: $0.entryIDs) && remaining.isDisjoint(with: $0.entryIDs) }
            .map(\.id)
    }

    /// What goes to disk while an answer is being written (A-10): this chat with the answer's text so far, marked
    /// `stopped`, so a quit or crash leaves it as a stopped answer. The finished answer is saved without the mark.
    public func writing(answer id: UUID, text: String) -> Conversation {
        var copy = self
        if let index = copy.messages.firstIndex(where: { $0.id == id }) {
            copy.messages[index].text = text
            copy.messages[index].stopped = true
        }
        copy.updatedAt = .now
        return copy
    }

    /// Turns that can be sent back to a model: failed answers and the question that caused them are dropped.
    public var sendable: [ChatMessage] {
        var result: [ChatMessage] = []
        for message in messages {
            // An answer cut off before any text arrived (saved at the question) is no answer to send back.
            if message.failed || (message.stopped == true && message.text.isEmpty) {
                if result.last?.role == .user { result.removeLast() }
                continue
            }
            result.append(message)
        }
        return result
    }
}

extension LibraryStore {
    public func conversation(_ id: String) -> Conversation? {
        read(chatFile(id))
    }

    /// Every saved chat, newest first. Unreadable files are skipped.
    public func allConversations() -> [Conversation] {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: chatFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { read($0) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func read(_ file: URL) -> Conversation? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Conversation.self, from: data)
        } catch {
            NSLog("Nab: could not read chat \(file.lastPathComponent): \(error)")
            Self.setAside(file)
            return nil
        }
    }

    public func save(_ conversation: Conversation) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: chatFolder, withIntermediateDirectories: true)
        try encoder.encode(conversation).write(to: chatFile(conversation.id), options: .atomic)
    }

    public func deleteConversation(_ id: String) throws {
        try Self.remove(chatFile(id))
    }

    private var chatFolder: URL {
        folder.deletingLastPathComponent().appending(path: "Chats", directoryHint: .isDirectory)
    }

    private func chatFile(_ id: String) -> URL {
        chatFolder.appending(path: Self.fileName(for: id))
    }
}

/// How a chat's videos are numbered for the model and for the timecodes it cites (A-11). The number is the video's
/// place in `Conversation.entryIDs`, so a record that cannot be read leaves a gap instead of renumbering the rest,
/// and a later change of the library's order changes nothing.
public enum PackNumbering {
    /// The readable videos with their 1-based place in `entryIDs`.
    public static func numbered<Item>(
        _ entryIDs: [String], readable: (String) -> Item?
    ) -> [(number: Int, item: Item)] {
        entryIDs.enumerated().compactMap { offset, id in readable(id).map { (number: offset + 1, item: $0) } }
    }

    /// The record a cited video number names; nil when it is out of range or not readable. No number means the
    /// first video.
    public static func entryID(forVideo video: Int?, in entryIDs: [String], readable: (String) -> Bool) -> String? {
        let index = (video ?? 1) - 1
        guard entryIDs.indices.contains(index), readable(entryIDs[index]) else { return nil }
        return entryIDs[index]
    }
}
