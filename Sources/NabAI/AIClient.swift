import Foundation
import NabCore
import Synchronization

/// One piece of an answer: text, or the id of the model that is answering (as the provider reports it).
public enum ReplyEvent: Sendable, Equatable {
    case text(String)
    case model(String)
}

/// What a request needs from the provider's model list: the list it has, a way to fetch it anew, and the ids that
/// refused server-side fallbacks. `ModelStore.source(for:apiKey:)` gives the live one; without one, a family can
/// not be resolved and the stored value is sent as it is.
public struct ModelSource: Sendable {
    public var models: @Sendable () async -> [ModelInfo]
    public var refresh: @Sendable () async throws -> [ModelInfo]
    public var noFallbacks: @Sendable () async -> Set<String>
    public var rememberNoFallbacks: @Sendable (String) async -> Void

    public init(
        models: @escaping @Sendable () async -> [ModelInfo],
        refresh: @escaping @Sendable () async throws -> [ModelInfo],
        noFallbacks: @escaping @Sendable () async -> Set<String> = { [] },
        rememberNoFallbacks: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.models = models
        self.refresh = refresh
        self.noFallbacks = noFallbacks
        self.rememberNoFallbacks = rememberNoFallbacks
    }
}

/// Sends one prompt to the configured provider and streams the answer back.
public struct AIClient: Sendable {
    public let settings: AISettings
    public let apiKey: String?
    private let session: URLSession
    private let source: ModelSource?

    public init(settings: AISettings, apiKey: String?, session: URLSession = .shared, models: ModelSource? = nil) {
        self.settings = settings
        self.apiKey = apiKey
        self.session = session
        source = models
    }

    /// The model name stored with an answer before the provider says which model answers: the stored value (a
    /// family reads as its name), or the provider when nothing is chosen.
    public var modelLabel: String {
        let model = settings.model.trimmingCharacters(in: .whitespaces)
        return model.isEmpty ? settings.kind.title : model
    }

    /// Why this configuration cannot run yet, if it cannot.
    public var problem: String? {
        if settings.kind.isCLI { return settings.command.isEmpty ? "Set the command in Settings." : nil }
        if settings.baseURL.isEmpty { return "Set the server address in Settings." }
        if (try? endpoint("")) == nil { return "The server address in Settings is not a valid URL." }
        if settings.kind.usesKey, settings.kind != .custom, (apiKey ?? "").isEmpty {
            return "Add your \(settings.kind.title) key in Settings."
        }
        if settings.model.trimmingCharacters(in: .whitespaces).isEmpty { return "Choose a model in Settings." }
        return nil
    }

    /// Streams the next assistant turn. `context` (the video pack) opens the first user message;
    /// `turns` alternate user and assistant and end with the user's new message.
    ///
    /// On the Anthropic API and OpenRouter a family is resolved to its newest id when the request goes out (the
    /// list is fetched first when there is none). When the provider says the model does not exist, the list is
    /// fetched again and a family is resolved and sent once more; a pinned id that is gone ends in one line.
    public func reply(context: String, turns: [ChatMessage]) -> AsyncThrowingStream<ReplyEvent, Error> {
        let system = settings.resolvedSystemPrompt
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let problem { throw NabError(problem) }
                    switch settings.kind {
                    case .claudeCLI, .codexCLI:
                        try await runCommand(
                            system: system, user: Self.flatten(context: context, turns: turns), continuation)
                    case .anthropic:
                        let messages = Self.anthropicMessages(context: context, turns: turns)
                        try await resolvingModel(continuation) { model, list in
                            try await anthropic(system: system, messages: messages, model: model, list, continuation)
                        }
                    default:
                        let messages = Self.plainMessages(context: context, turns: turns)
                        try await resolvingModel(continuation) { model, _ in
                            try await openAICompatible(system: system, messages: messages, model: model, continuation)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The context rides in its own block with a cache breakpoint, so every follow-up question
    /// re-reads it from the prompt cache instead of paying for it again.
    static func anthropicMessages(context: String, turns: [ChatMessage]) -> [[String: Any]] {
        turns.enumerated().map { index, turn in
            if index == 0 {
                return [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": context, "cache_control": ["type": "ephemeral"]],
                        ["type": "text", "text": turn.text],
                    ],
                ]
            }
            return ["role": turn.role.rawValue, "content": turn.text]
        }
    }

    static func plainMessages(context: String, turns: [ChatMessage]) -> [[String: Any]] {
        turns.enumerated().map { index, turn in
            ["role": turn.role.rawValue, "content": index == 0 ? context + "\n\n" + turn.text : turn.text]
        }
    }

    /// One prompt for command-line tools, which take a single message.
    static func flatten(context: String, turns: [ChatMessage]) -> String {
        guard turns.count > 1, let last = turns.last else { return context + "\n\n" + (turns.first?.text ?? "") }
        let history = turns.dropLast().map { ($0.role == .user ? "User: " : "Assistant: ") + $0.text }.joined(
            separator: "\n\n")
        return context + "\n\n<conversation_so_far>\n" + history + "\n</conversation_so_far>\n\nUser: " + last.text
    }

    // MARK: Choosing the model of a request

    /// Resolves the stored value, sends, and on "model not found" fetches the list again and, for a family,
    /// resolves and sends once more. `send` gets the id and the list it was resolved against.
    private func resolvingModel(
        _ out: AsyncThrowingStream<ReplyEvent, Error>.Continuation,
        send: (String, [ModelInfo]) async throws -> Void
    ) async throws {
        let value = settings.model.trimmingCharacters(in: .whitespaces)
        let isFamily = ModelCatalog.selection(stored: value, kind: settings.kind) == .family(value)
        var list = await source?.models() ?? []
        var model = try await resolve(value, &list)
        do {
            try await send(model, list)
        } catch let failure as HTTPFailure where failure.modelNotFound && source != nil {
            list = try await source?.refresh() ?? list
            guard isFamily else {
                throw NabError("\(ModelNames.display(value)) is no longer available. Choose another model.")
            }
            let again = try await resolve(value, &list)
            guard again != model else { throw failure }
            model = again
            try await send(model, list)
        }
    }

    /// The id a request carries for `value`. Without a model source a value goes out as it is.
    private func resolve(_ value: String, _ list: inout [ModelInfo]) async throws -> String {
        guard let source else { return value }
        switch ModelCatalog.resolve(value, kind: settings.kind, models: list) {
        case .id(let id): return id
        case .needsList:
            list = try await source.refresh()
            return try await resolve(value, &list)
        case .unknownFamily(let name):
            throw NabError(
                "\(ModelCatalog.title(ofFamily: name)) isn't available on this account. Choose another model.")
        case .flagless, .alias: return value
        }
    }

    /// Model ids the server offers, sorted.
    public func models() async throws -> [String] {
        try await listModels().map(\.id).sorted()
    }

    /// How long a model list request may take before the fetch counts as failed.
    static let listTimeout: TimeInterval = 8

    /// The models the provider lists, in its order. Anthropic's list is paged and read to the end; Anthropic and
    /// OpenRouter give names, dates and (Anthropic) output limits. The CLIs list nothing. Failures are
    /// `ModelListError`s carrying the HTTP status when the server answered.
    public func listModels() async throws -> [ModelInfo] {
        guard !settings.kind.isCLI else { return [] }
        var models: [ModelInfo] = []
        var after: String?
        repeat {
            var url = try endpoint("/models")
            if settings.kind == .anthropic {
                url.append(queryItems: [URLQueryItem(name: "limit", value: "1000")])
                if let after { url.append(queryItems: [URLQueryItem(name: "after_id", value: after)]) }
            }
            var request = URLRequest(url: url, timeoutInterval: Self.listTimeout)
            authorize(&request)
            let data: Data
            do {
                let (body, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw ModelListError(status: http.statusCode, message: Self.message(http.statusCode, body))
                }
                data = body
            } catch let error as ModelListError {
                throw error
            } catch {
                throw ModelListError(status: nil, message: error.localizedDescription)
            }
            let page = try Self.modelPage(data)
            models += page.models
            after = page.hasMore ? page.lastID : nil
        } while after != nil
        return models
    }

    /// One page of a `/models` answer: `data` with `id` and, where the provider gives them, `display_name` or
    /// `name`, `created_at` (ISO 8601) or `created` (Unix seconds) and `max_tokens`; Anthropic adds `has_more` and
    /// `last_id`.
    static func modelPage(_ data: Data) throws -> (models: [ModelInfo], hasMore: Bool, lastID: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let list = json["data"] as? [[String: Any]]
        else { throw ModelListError(status: nil, message: "The server's model list could not be read.") }
        let models = list.compactMap { item -> ModelInfo? in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            let created =
                (item["created_at"] as? String).flatMap(Self.date)
                ?? (item["created"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return ModelInfo(
                id: id, name: (item["display_name"] as? String) ?? (item["name"] as? String), created: created,
                maxOutput: (item["max_tokens"] as? NSNumber)?.intValue)
        }
        return (models, json["has_more"] as? Bool ?? false, json["last_id"] as? String)
    }

    private static func date(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// The server's own words for a failed request, or the status alone.
    private static func message(_ status: Int, _ body: Data) -> String {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let text = ((json?["error"] as? [String: Any])?["message"] as? String) ?? (json?["error"] as? String)
        return "HTTP \(status): \(text ?? HTTPURLResponse.localizedString(forStatusCode: status))"
    }

    // MARK: Anthropic

    /// The most output a request asks for: 64k, or less when the model's listed limit is lower.
    static func maxTokens(for model: String, in list: [ModelInfo]) -> Int {
        min(64000, list.first { $0.id == model }?.maxOutput ?? 64000)
    }

    /// Raw HTTP: there is no official Swift SDK. A Claude model is asked for server-side fallbacks, so a classifier
    /// refusal is retried on another model instead of failing. A model the API refuses them for is sent once more
    /// without, and remembered, so later requests go out without them.
    private func anthropic(
        system: String, messages: [[String: Any]], model: String, _ list: [ModelInfo],
        _ out: AsyncThrowingStream<ReplyEvent, Error>.Continuation
    ) async throws {
        let refused = await source?.noFallbacks() ?? []
        let fallbacks = model.hasPrefix("claude-") && !refused.contains(model)
        do {
            try await anthropicRequest(system: system, messages: messages, model: model, list, fallbacks, out)
        } catch let failure as HTTPFailure
            where fallbacks && failure.status == 400 && failure.message.contains("fallbacks")
        {
            await source?.rememberNoFallbacks(model)
            try await anthropicRequest(system: system, messages: messages, model: model, list, false, out)
        }
    }

    private func anthropicRequest(
        system: String, messages: [[String: Any]], model: String, _ list: [ModelInfo], _ fallbacks: Bool,
        _ out: AsyncThrowingStream<ReplyEvent, Error>.Continuation
    ) async throws {
        var request = URLRequest(url: try endpoint("/messages"))
        request.httpMethod = "POST"
        authorize(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model,
            "max_tokens": Self.maxTokens(for: model, in: list),
            "stream": true,
            "system": system,
            "messages": messages,
        ]
        if fallbacks {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        out.yield(.model(model))
        try await events(request) { json in
            switch json["type"] as? String {
            case "message_start":
                // With fallbacks another model may answer; the stream says which.
                if let answering = (json["message"] as? [String: Any])?["model"] as? String, answering != model {
                    out.yield(.model(answering))
                }
            case "content_block_delta":
                let delta = json["delta"] as? [String: Any]
                if delta?["type"] as? String == "text_delta", let text = delta?["text"] as? String {
                    out.yield(.text(text))
                }
            case "message_delta":
                if (json["delta"] as? [String: Any])?["stop_reason"] as? String == "refusal" {
                    throw NabError("The model declined to answer.")
                }
            case "error":
                throw NabError(
                    ((json["error"] as? [String: Any])?["message"] as? String) ?? "The API returned an error.")
            default: break
            }
        }
    }

    // MARK: OpenAI-compatible

    private func openAICompatible(
        system: String, messages: [[String: Any]], model: String,
        _ out: AsyncThrowingStream<ReplyEvent, Error>.Continuation
    ) async throws {
        var request = URLRequest(url: try endpoint("/chat/completions"))
        request.httpMethod = "POST"
        authorize(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if settings.kind == .openRouter {
            request.setValue("https://github.com/tunatavsan/nab", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("Nab", forHTTPHeaderField: "X-Title")
        }
        request.httpBody = try JSONSerialization.data(
            withJSONObject: [
                "model": model,
                "stream": true,
                "messages": [["role": "system", "content": system]] + messages,
            ] as [String: Any])

        out.yield(.model(model))
        var reported = model
        try await events(request) { json in
            if let error = json["error"] as? [String: Any] {
                throw NabError(error["message"] as? String ?? "The server returned an error.")
            }
            if let answering = json["model"] as? String, !answering.isEmpty, answering != reported {
                reported = answering
                out.yield(.model(answering))
            }
            let choice = (json["choices"] as? [[String: Any]])?.first
            if let text = (choice?["delta"] as? [String: Any])?["content"] as? String { out.yield(.text(text)) }
        }
    }

    /// Reads a server-sent event stream and hands each event's JSON data to `handle`.
    private func events(_ request: URLRequest, handle: ([String: Any]) throws -> Void) async throws {
        var request = request
        request.timeoutInterval = 300
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes.prefix(4096) { body.append(byte) }
            try Self.check(response, body)
        }
        var parser = ServerSentEvents()
        try await Self.eachLine(of: bytes) { line in
            // The end of the stream ends the last event too.
            guard let payload = parser.feed(line ?? "") else { return true }
            if payload == "[DONE]" { return false }
            if let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] {
                try handle(json)
            }
            return true
        }
    }

    /// Calls `body` with each line of `bytes`, blank lines included, then once with nil at the end; `body` returns
    /// false to stop. `AsyncBytes.lines` drops blank lines, and here they carry meaning: one ends a server-sent
    /// event, and one separates two paragraphs of a command's Markdown answer.
    static func eachLine<Bytes: AsyncSequence>(
        of bytes: Bytes, _ body: (String?) throws -> Bool
    ) async throws where Bytes.Element == UInt8 {
        var line = Data()
        for try await byte in bytes {
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                continue
            }
            if line.last == UInt8(ascii: "\r") { line.removeLast() }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            guard try body(text) else { return }
        }
        if !line.isEmpty { guard try body(String(decoding: line, as: UTF8.self)) else { return } }
        _ = try body(nil)
    }

    private func authorize(_ request: inout URLRequest) {
        if settings.kind == .anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        guard let key = apiKey, !key.isEmpty else { return }
        if settings.kind == .anthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    /// The server address from Settings plus `path`. The address is typed by the user, so it is checked rather
    /// than trusted.
    func endpoint(_ path: String) throws -> URL {
        let base = settings.baseURL.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: (base.hasSuffix("/") ? String(base.dropLast()) : base) + path),
            ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil
        else { throw NabError("The server address in Settings is not a valid URL.") }
        return url
    }

    private static func check(_ response: URLResponse, _ body: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        let message = (error?["message"] as? String) ?? String(data: body, encoding: .utf8)?.prefix(200).description
        throw HTTPFailure(
            status: http.statusCode, type: error?["type"] as? String, message: message ?? "request failed")
    }

    // MARK: Command line

    /// The environment a CLI provider runs in: the app's, with the install folders on PATH, and the values the
    /// command refers to. The effort is a value here and never part of the command text.
    static func commandEnvironment(
        settings: AISettings, system: String, base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment = CLIPath.environment(base)
        environment["NAB_SYSTEM"] = system
        environment["NAB_MODEL"] = settings.model.trimmingCharacters(in: .whitespaces)
        environment["NAB_EFFORT"] = settings.effort.trimmingCharacters(in: .whitespaces)
        return environment
    }

    /// Runs the CLI in the user's login shell from an empty folder (so no project instructions are
    /// picked up), writes the prompt to stdin and streams stdout.
    private func runCommand(system: String, user: String, _ out: AsyncThrowingStream<ReplyEvent, Error>.Continuation)
        async throws
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", settings.command]
        let folder = FileManager.default.temporaryDirectory.appending(path: "nab-ai", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.currentDirectoryURL = folder
        process.environment = Self.commandEnvironment(settings: settings, system: system)

        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        // stderr is drained as it arrives: a command that fills the pipe buffer would otherwise block before it
        // closes stdout, and this side would wait for it forever. Only the end is kept for the error message.
        let errorTail = OutputTail()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            // An empty read is the end of the stream; without removing the handler it would fire again at once.
            if chunk.isEmpty { handle.readabilityHandler = nil }
            errorTail.append(chunk)
        }
        // The exit is awaited, not waited for, so a long answer does not hold a thread of the shared pool.
        let exit = AsyncStream<Int32> { continuation in
            process.terminationHandler = { process in
                continuation.yield(process.terminationStatus)
                continuation.finish()
            }
        }
        defer {
            Self.stop(process)
            errors.fileHandleForReading.readabilityHandler = nil
        }
        try process.run()

        // Codex has no system prompt flag; it reads both from stdin.
        let prompt = settings.kind == .codexCLI ? system + "\n\n" + user : user
        let writer = input.fileHandleForWriting
        // A command that exits without reading its input would raise SIGPIPE here and end the app.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: Data(prompt.utf8))
            try? writer.close()
        }

        // Claude Code's stream-json carries token deltas; any other output is passed through as text.
        let structured = settings.command.contains("stream-json")
        var streamed = false
        var failure: String?
        try await withTaskCancellationHandler {
            try await Self.eachLine(of: output.fileHandleForReading.bytes) { line in
                guard let line else { return false }
                guard structured else {
                    out.yield(.text(line + "\n"))
                    return true
                }
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                    return true
                }
                switch json["type"] as? String {
                case "system":
                    // The init message names the model that will answer, an alias already resolved.
                    if json["subtype"] as? String == "init", let model = json["model"] as? String, !model.isEmpty {
                        out.yield(.model(model))
                    }
                case "stream_event":
                    let event = json["event"] as? [String: Any]
                    let delta = event?["delta"] as? [String: Any]
                    if event?["type"] as? String == "message_start",
                        let model = (event?["message"] as? [String: Any])?["model"] as? String, !model.isEmpty
                    {
                        out.yield(.model(model))
                    }
                    if event?["type"] as? String == "content_block_delta", delta?["type"] as? String == "text_delta",
                        let text = delta?["text"] as? String
                    {
                        streamed = true
                        out.yield(.text(text))
                    }
                case "result":
                    let result = json["result"] as? String
                    if json["is_error"] as? Bool == true {
                        failure = result ?? "Claude Code reported an error."
                    } else if !streamed, let result {
                        out.yield(.text(result))
                    }
                default: break
                }
                return true
            }
        } onCancel: {
            Self.stop(process)
        }
        var status: Int32 = 0
        for await code in exit { status = code }
        try Task.checkCancellation()
        if let failure { throw NabError(failure) }
        if status != 0 {
            // The last lines of stderr explain the failure and may still be on their way from the reading queue.
            for _ in 0..<10 where !errorTail.isClosed { try? await Task.sleep(for: .milliseconds(50)) }
            // 127 is the shell saying it found no such program: say that, not the shell's own words.
            if status == 127, let program = ProviderProbe.executable(in: settings.command) {
                throw NabError("\(program) is not installed.")
            }
            let message = errorTail.text.map { ": \($0)" } ?? "."
            throw NabError("The command failed (exit \(status))\(message)")
        }
    }
}

extension AIClient {
    /// Asks the command to end, then forces it two seconds later if it is still running, since a command can
    /// ignore SIGTERM.
    fileprivate static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// A provider's HTTP error: the status, the error type when the body names one, and the provider's words.
struct HTTPFailure: Error, LocalizedError, Equatable {
    let status: Int
    let type: String?
    let message: String

    var errorDescription: String? { "HTTP \(status): \(message)" }

    /// The provider does not know the model: Anthropic's `not_found_error`, or a 400/404 that says so about the model.
    var modelNotFound: Bool {
        if type == "not_found_error" { return true }
        guard status == 404 || status == 400 else { return false }
        let text = message.lowercased()
        return text.contains("model")
            && ["not found", "not_found", "does not exist", "not a valid model", "no such model", "unknown model"]
                .contains { text.contains($0) }
    }
}

/// Splits a server-sent event stream into event payloads, following the WHATWG rules Nab needs: `data:` lines
/// of one event are joined with newlines, a blank line ends the event, and comments and other fields are ignored.
struct ServerSentEvents {
    private var data: [String] = []

    /// Takes one line without its line break and returns an event's data when the line completes one.
    mutating func feed(_ line: String) -> String? {
        let line = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if line.isEmpty {
            defer { data.removeAll() }
            return data.isEmpty ? nil : data.joined(separator: "\n")
        }
        guard line.hasPrefix("data:") else { return nil }
        let value = line.dropFirst(5)
        data.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
        return nil
    }
}

/// The last few kilobytes a process wrote, collected from a background queue.
private final class OutputTail: Sendable {
    private let state = Mutex((data: Data(), closed: false))
    private let limit = 4096

    /// An empty chunk marks the end of the stream.
    func append(_ chunk: Data) {
        state.withLock {
            if chunk.isEmpty { $0.closed = true }
            $0.data.append(chunk)
            if $0.data.count > limit * 2 { $0.data.removeFirst($0.data.count - limit) }
        }
    }

    var isClosed: Bool { state.withLock { $0.closed } }

    var text: String? {
        let tail = state.withLock { $0.data.suffix(limit) }
        let message = String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? nil : String(message.suffix(300))
    }
}
