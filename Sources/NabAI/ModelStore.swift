import Foundation
import Observation

/// Why a provider's model list could not be fetched. `status` is the HTTP status when the server answered.
public struct ModelListError: Error, Equatable, Sendable, LocalizedError {
    public let status: Int?
    public let message: String

    public init(status: Int?, message: String) {
        self.status = status
        self.message = message
    }

    /// The server turned the key down.
    public var keyRejected: Bool { status == 401 || status == 403 }
    public var errorDescription: String? { message }
}

/// The providers' model lists and what each family last resolved to, kept in `models.json` in the data folder (it
/// follows `NAB_DATA_DIR`). A list stays until a newer one arrives, so a slow or failed fetch never empties a menu.
/// A file that cannot be read is an empty catalog.
@MainActor
@Observable
public final class ModelStore {
    /// One provider's part of the file.
    public struct Record: Codable, Equatable, Sendable {
        public var fetchedAt: Date?
        public var models: [ModelInfo] = []
        /// Family → the id that last actually answered.
        public var lastResolved: [String: String] = [:]
        /// Ids the Anthropic API refused `fallbacks` for; their requests go out without it.
        public var noFallbacks: [String] = []

        public init(
            fetchedAt: Date? = nil, models: [ModelInfo] = [], lastResolved: [String: String] = [:],
            noFallbacks: [String] = []
        ) {
            self.fetchedAt = fetchedAt
            self.models = models
            self.lastResolved = lastResolved
            self.noFallbacks = noFallbacks
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Field by field: a value this build cannot read costs that field, not the provider's record.
            fetchedAt = (try? c.decodeIfPresent(Date.self, forKey: .fetchedAt)) ?? nil
            models =
                ((try? c.decodeIfPresent([Lenient<ModelInfo>].self, forKey: .models)) ?? nil)?.compactMap(\.value) ?? []
            lastResolved = ((try? c.decodeIfPresent([String: String].self, forKey: .lastResolved)) ?? nil) ?? [:]
            noFallbacks = ((try? c.decodeIfPresent([String].self, forKey: .noFallbacks)) ?? nil) ?? []
        }
    }

    /// A fetch: loading (the old list still shows), failed with the provider's message, or done.
    public enum State: Equatable, Sendable {
        case idle, loading, loaded
        case failed(ModelListError)
    }

    public typealias Fetch = @Sendable (AISettings, String?) async throws -> [ModelInfo]

    /// A list older than this is fetched again when a model menu opens.
    public static let staleAfter: TimeInterval = 24 * 60 * 60

    public private(set) var records: [ProviderKind: Record]
    public private(set) var states: [ProviderKind: State] = [:]
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private var running: [ProviderKind: Task<Void, Never>] = [:]

    /// `timeout` bounds a whole fetch, every page included; a fetch that runs over it fails and is cancelled.
    public init(
        file: URL?, fetch: @escaping Fetch = ModelStore.live(), timeout: Duration = .seconds(8),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.file = file
        self.fetch = fetch
        self.timeout = timeout
        self.now = now
        records = file.flatMap { try? Data(contentsOf: $0) }.map(Self.decode) ?? [:]
    }

    /// Fetches with the provider's own client; `session` is for tests.
    public nonisolated static func live(session: URLSession = .shared) -> Fetch {
        { settings, key in try await AIClient(settings: settings, apiKey: key, session: session).listModels() }
    }

    public func models(_ kind: ProviderKind) -> [ModelInfo] { records[kind]?.models ?? [] }
    public func lastResolved(_ kind: ProviderKind) -> [String: String] { records[kind]?.lastResolved ?? [:] }
    public func noFallbacks(_ kind: ProviderKind) -> Set<String> { Set(records[kind]?.noFallbacks ?? []) }
    public func state(_ kind: ProviderKind) -> State { states[kind] ?? .idle }

    /// Never fetched, or fetched more than a day ago.
    public func isStale(_ kind: ProviderKind) -> Bool {
        guard let fetched = records[kind]?.fetchedAt else { return true }
        return now().timeIntervalSince(fetched) > Self.staleAfter
    }

    /// Fetches the list of `settings.kind`. The CLIs list nothing. A fetch already running for the provider is
    /// waited for instead of started again. The old list stays until the new one arrives, and stays after a failure.
    public func refresh(_ settings: AISettings, apiKey: String?) async {
        let kind = settings.kind
        guard !kind.isCLI else { return }
        if let task = running[kind] { return await task.value }
        states[kind] = .loading
        let fetch = fetch
        let timeout = timeout
        let task = Task { @MainActor in
            do {
                let list = try await Self.within(timeout) { try await fetch(settings, apiKey) }
                var record = records[kind] ?? Record()
                record.models = list
                record.fetchedAt = now()
                records[kind] = record
                states[kind] = .loaded
                save()
            } catch let error as ModelListError {
                states[kind] = .failed(error)
            } catch {
                states[kind] = .failed(ModelListError(status: nil, message: error.localizedDescription))
            }
            running[kind] = nil
        }
        running[kind] = task
        await task.value
    }

    /// What a request reads from and writes to this store for `settings.kind`. Its `refresh` throws the fetch's
    /// own error, so a request that needed the list fails with the network's words.
    public func source(for settings: AISettings, apiKey: String?) -> ModelSource {
        let kind = settings.kind
        return ModelSource(
            models: { await self.models(kind) },
            refresh: {
                await self.refresh(settings, apiKey: apiKey)
                if case .failed(let error) = await self.state(kind) { throw error }
                return await self.models(kind)
            },
            noFallbacks: { await self.noFallbacks(kind) },
            rememberNoFallbacks: { await self.recordNoFallbacks(kind: kind, id: $0) })
    }

    /// Fetches when the list is missing or more than a day old.
    public func refreshIfStale(_ settings: AISettings, apiKey: String?) async {
        if isStale(settings.kind) { await refresh(settings, apiKey: apiKey) }
    }

    /// An answer came back from `id` for a family choice; the menus show it as "now <version>".
    public func recordAnswer(kind: ProviderKind, family: String, id: String) {
        guard records[kind]?.lastResolved[family] != id else { return }
        records[kind, default: Record()].lastResolved[family] = id
        save()
    }

    /// The Anthropic API refused `fallbacks` for this model; later requests leave it out.
    public func recordNoFallbacks(kind: ProviderKind, id: String) {
        guard !(records[kind]?.noFallbacks.contains(id) ?? false) else { return }
        records[kind, default: Record()].noFallbacks.append(id)
        save()
    }

    /// Runs `work`, or fails when it takes longer than `limit` (and cancels it).
    nonisolated static func within<T: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw ModelListError(status: nil, message: "The model list took too long to arrive.")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    // MARK: File

    /// Every provider this build knows; unknown providers and unreadable records are skipped, a broken file is empty.
    nonisolated static func decode(_ data: Data) -> [ProviderKind: Record] {
        guard let raw = try? decoder.decode([String: Lenient<Record>].self, from: data) else { return [:] }
        var records: [ProviderKind: Record] = [:]
        for (key, record) in raw {
            if let kind = ProviderKind(rawValue: key), let value = record.value { records[kind] = value }
        }
        return records
    }

    nonisolated static func encode(_ records: [ProviderKind: Record]) throws -> Data {
        try encoder.encode(Dictionary(uniqueKeysWithValues: records.map { ($0.key.rawValue, $0.value) }))
    }

    private func save() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encode(records).write(to: file, options: .atomic)
        } catch {
            NSLog("Nab: model list not saved: \(error)")
        }
    }

    private nonisolated static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}

/// Decodes a value or nothing, so one bad element does not cost its neighbours.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}
