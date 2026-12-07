import Foundation
import Synchronization
import Testing

@testable import NabAI

@Suite("Model lists: fetch, store, choose by itself, migrate")
@MainActor
struct ModelStoreTests {
    private func settings(_ kind: ProviderKind, _ baseURL: String = "https://unused.test/v1") -> AISettings {
        var settings = AISettings()
        settings.kind = kind
        settings.baseURL = baseURL
        return settings
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "nab-models-\(UUID().uuidString)/models.json")
    }

    @Test func anthropicListIsReadPageByPage() async throws {
        let server = ListServer { request in
            let after = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?
                .first { $0.name == "after_id" }?.value
            guard after == "claude-opus-9-0" else {
                return (
                    200,
                    #"{"data":[{"id":"claude-opus-9-0","display_name":"Claude Opus 9","created_at":"2027-01-02T00:00:00Z","max_tokens":64000}],"has_more":true,"last_id":"claude-opus-9-0"}"#
                )
            }
            return (
                200, #"{"data":[{"id":"claude-haiku-9-0","created_at":"2026-12-01T10:00:00.123Z"}],"has_more":false}"#
            )
        }
        let models = try await AIClient(
            settings: settings(.anthropic, server.baseURL), apiKey: "key", session: server.session
        ).listModels()
        #expect(models.map(\.id) == ["claude-opus-9-0", "claude-haiku-9-0"])
        #expect(models[0].name == "Claude Opus 9" && models[0].maxOutput == 64000)
        #expect(models[0].created == Date(timeIntervalSince1970: 1_798_848_000))
        #expect(models[1].created != nil)
        #expect(server.requests.map { $0.url?.query() } == ["limit=1000", "limit=1000&after_id=claude-opus-9-0"])
        #expect(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "x-api-key") == "key" })

        let router = ListServer { _ in
            (
                200,
                #"{"data":[{"id":"anthropic/claude-opus-9","name":"Anthropic: Claude Opus 9","created":1798848000}]}"#
            )
        }
        let listed = try await AIClient(
            settings: settings(.openRouter, router.baseURL), apiKey: "key", session: router.session
        ).listModels()
        #expect(
            listed == [
                ModelInfo(
                    id: "anthropic/claude-opus-9", name: "Anthropic: Claude Opus 9",
                    created: Date(timeIntervalSince1970: 1_798_848_000))
            ])
        #expect(router.requests.map { $0.url?.query() } == [nil])
    }

    @Test func aRejectedKeyIsAFailureWithTheServersWordsAndTheOldListStays() async throws {
        let server = ListServer { _ in
            (401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)
        }
        let file = temporaryFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ModelStore.encode([.anthropic: .init(fetchedAt: .distantPast, models: [ModelInfo(id: "claude-opus-1-0")])])
            .write(to: file)
        let store = ModelStore(file: file, fetch: ModelStore.live(session: server.session))
        await store.refresh(settings(.anthropic, server.baseURL), apiKey: "wrong")
        let failure = ModelListError(status: 401, message: "HTTP 401: invalid x-api-key")
        #expect(store.state(.anthropic) == .failed(failure))
        #expect(failure.keyRejected && !ModelListError(status: 500, message: "").keyRejected)
        #expect(store.models(.anthropic).map(\.id) == ["claude-opus-1-0"])
    }

    @Test func aListThatNeverComesTimesOut() async throws {
        let server = ListServer { _ in nil }
        let store = ModelStore(file: nil, fetch: ModelStore.live(session: server.session), timeout: .milliseconds(200))
        let started = ContinuousClock.now
        await store.refresh(settings(.anthropic, server.baseURL), apiKey: "key")
        #expect(
            store.state(.anthropic)
                == .failed(ModelListError(status: nil, message: "The model list took too long to arrive.")))
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(server.requests.count == 1)
    }

    @Test func theOldListStaysUntilTheNewOneArrives() async throws {
        let file = temporaryFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ModelStore.encode([.anthropic: .init(models: [ModelInfo(id: "claude-opus-1-0")])]).write(to: file)
        let gate = OpenGate()
        let calls = Shared(0)
        let store = ModelStore(
            file: file,
            fetch: { _, _ in
                calls.update { $0 += 1 }
                await gate.wait()
                return [ModelInfo(id: "claude-opus-2-0")]
            })
        let first = Task { await store.refresh(settings(.anthropic), apiKey: "key") }
        let second = Task { await store.refresh(settings(.anthropic), apiKey: "key") }
        for _ in 0..<1000 where store.state(.anthropic) != .loading { await Task.yield() }
        #expect(store.state(.anthropic) == .loading)
        #expect(store.models(.anthropic).map(\.id) == ["claude-opus-1-0"])
        await gate.open()
        await first.value
        await second.value
        #expect(store.state(.anthropic) == .loaded)
        #expect(store.models(.anthropic).map(\.id) == ["claude-opus-2-0"])
        #expect(calls.value == 1)
    }

    @Test func aFetchedListIsSavedAndGoesStaleAfterADay() async throws {
        let file = temporaryFile()
        let clock = Shared(Date(timeIntervalSince1970: 1_800_000_000))
        let calls = Shared(0)
        let store = ModelStore(
            file: file,
            fetch: { _, _ in
                calls.update { $0 += 1 }
                return [ModelInfo(id: "claude-opus-9-0")]
            }, now: { clock.value })
        await store.refresh(settings(.claudeCLI), apiKey: nil)
        #expect(calls.value == 0)
        #expect(store.isStale(.anthropic))
        await store.refreshIfStale(settings(.anthropic), apiKey: "key")
        await store.refreshIfStale(settings(.anthropic), apiKey: "key")
        #expect(calls.value == 1)
        #expect(ModelStore(file: file).models(.anthropic).map(\.id) == ["claude-opus-9-0"])
        clock.update { $0 += ModelStore.staleAfter + 60 }
        #expect(store.isStale(.anthropic))

        store.recordAnswer(kind: .anthropic, family: "opus", id: "claude-opus-9-0")
        store.recordNoFallbacks(kind: .anthropic, id: "claude-opus-9-0")
        let reread = ModelStore(file: file)
        #expect(reread.lastResolved(.anthropic) == ["opus": "claude-opus-9-0"])
        #expect(reread.noFallbacks(.anthropic) == ["claude-opus-9-0"])
        #expect(reread.lastResolved(.openRouter).isEmpty)
    }

    @Test func theModelsFileReadsBothWays() throws {
        let records: [ProviderKind: ModelStore.Record] = [
            .anthropic: .init(
                fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                models: [
                    ModelInfo(
                        id: "claude-opus-9-0", name: "Claude Opus 9",
                        created: Date(timeIntervalSince1970: 1_790_000_000),
                        maxOutput: 64000)
                ], lastResolved: ["opus": "claude-opus-9-0"], noFallbacks: ["claude-opus-9-0"]),
            .openRouter: .init(models: [ModelInfo(id: "anthropic/claude-opus-9")]),
        ]
        #expect(ModelStore.decode(try ModelStore.encode(records)) == records)

        // A file from a newer build: fields and providers this one does not know, and values it cannot read.
        let newer = Data(
            #"""
            {"anthropic":{"fetchedAt":"not a date","models":[{"id":"claude-opus-9-0","name":"Claude Opus 9","tier":"max"},{"name":"no id"}],"lastResolved":{"opus":"claude-opus-9-0"},"pricing":{}},
             "gemini":{"models":[]},
             "openRouter":{"models":"broken","noFallbacks":["x"]}}
            """#.utf8)
        let read = ModelStore.decode(newer)
        #expect(Set(read.keys) == [.anthropic, .openRouter])
        #expect(
            read[.anthropic]
                == .init(
                    models: [ModelInfo(id: "claude-opus-9-0", name: "Claude Opus 9")],
                    lastResolved: ["opus": "claude-opus-9-0"]))
        #expect(read[.openRouter] == .init(noFallbacks: ["x"]))
        #expect(ModelStore.decode(Data("{".utf8)).isEmpty && ModelStore.decode(Data()).isEmpty)

        let broken = temporaryFile()
        try FileManager.default.createDirectory(
            at: broken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[1,2".utf8).write(to: broken)
        #expect(ModelStore(file: broken).records.isEmpty)
    }

    @Test func nabChoosesAFamilyByItselfOnlyOnAnthropicAndOpenRouter() {
        let withOpus = [ModelInfo(id: "claude-sonnet-9-0"), ModelInfo(id: "claude-opus-9-0")]
        let withoutOpus = [ModelInfo(id: "claude-haiku-9-0"), ModelInfo(id: "claude-sonnet-9-0")]
        #expect(
            ModelCatalog.replacement(stored: "", kind: .anthropic, models: withOpus) == .init(model: "opus", note: nil))
        #expect(
            ModelCatalog.replacement(stored: " ", kind: .anthropic, models: withoutOpus)
                == .init(model: "sonnet", note: nil))
        #expect(
            ModelCatalog.replacement(stored: "opus", kind: .anthropic, models: withoutOpus)
                == .init(model: "sonnet", note: "Opus isn't available on this account. Using Sonnet."))
        #expect(ModelCatalog.replacement(stored: "sonnet", kind: .anthropic, models: withoutOpus) == nil)
        // A pinned id is never swapped by itself, even when the list no longer has it.
        #expect(ModelCatalog.replacement(stored: "claude-opus-1-0", kind: .anthropic, models: withoutOpus) == nil)
        let router = [ModelInfo(id: "openai/gpt-9"), ModelInfo(id: "anthropic/claude-opus-9")]
        #expect(ModelCatalog.replacement(stored: "", kind: .openRouter, models: router)?.model == "opus")
        for kind in [ProviderKind.openAI, .ollama, .lmStudio, .custom, .claudeCLI, .codexCLI] {
            #expect(ModelCatalog.replacement(stored: "", kind: kind, models: withOpus) == nil)
        }
        #expect(ModelCatalog.replacement(stored: "", kind: .anthropic, models: []) == nil)
    }

    @Test func oldFixedIDsBecomeFamiliesOnceWhenTheSettingsLoad() throws {
        let suite = "nab-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // A fresh install has nothing to turn and stays unsaved.
        _ = AISettings.load(from: defaults)
        #expect(defaults.data(forKey: "ai.settings") == nil)
        #expect(defaults.bool(forKey: AISettings.migratedKey))

        defaults.removeObject(forKey: AISettings.migratedKey)
        var old = AISettings()
        old.models = [
            .claudeCLI: "claude-opus-5-5", .anthropic: "claude-sonnet-5-5", .openRouter: "anthropic/claude-haiku-5-5",
            .ollama: "claude-opus-5-5",
        ]
        old.save(to: defaults)
        let migrated = AISettings.load(from: defaults)
        #expect(
            migrated.models == [
                .claudeCLI: "opus", .anthropic: "sonnet", .openRouter: "haiku", .ollama: "claude-opus-5-5",
            ])
        #expect(AISettings.load(from: defaults).models == migrated.models)

        // Once: an old id stored after the migration is the user's own pin and stays.
        var later = migrated
        later.models[.anthropic] = "claude-sonnet-5-5"
        later.save(to: defaults)
        #expect(AISettings.load(from: defaults).models[.anthropic] == "claude-sonnet-5-5")

        // 0.2.0 did not store its default, so an Anthropic user with no entry meant the newest opus all along.
        var unset = AISettings()
        unset.kind = .anthropic
        #expect(unset.model == "opus")
    }
}

/// A server whose answer depends on the request; a handler that returns nil never answers (until the request is
/// cancelled). Each server has its own host, so tests running in parallel never see each other's requests.
struct ListServer {
    typealias Handler = @Sendable (URLRequest) -> (status: Int, body: String)?

    let host = "\(UUID().uuidString.lowercased()).test"
    let session: URLSession
    var baseURL: String { "https://\(host)/v1" }
    var requests: [URLRequest] { ListProtocol.requests.withLock { $0[host] ?? [] } }

    init(_ handler: @escaping Handler) {
        ListProtocol.handlers.withLock { [host] in $0[host] = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ListProtocol.self]
        session = URLSession(configuration: configuration)
    }
}

/// Serves `ListServer` answers. URLSession creates and drives each instance on its own queue; the shared tables are
/// behind a `Mutex`.
final class ListProtocol: URLProtocol, @unchecked Sendable {
    static let handlers = Mutex<[String: ListServer.Handler]>([:])
    static let requests = Mutex<[String: [URLRequest]]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let handler = Self.handlers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        // URLSession hands an uploaded body to a protocol as a stream; the handler and the record get it as data.
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            request.httpBody = data
        }
        Self.requests.withLock { $0[host, default: []].append(request) }
        guard let answer = handler(request),
            let response = HTTPURLResponse(
                url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Holds waiters until opened.
actor OpenGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

/// A value closures share across actors.
final class Shared<Value: Sendable>: Sendable {
    private let lock: Mutex<Value>
    init(_ value: Value) { lock = Mutex(value) }
    var value: Value { lock.withLock { $0 } }
    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&$0) } }
}
