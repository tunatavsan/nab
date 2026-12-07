import Foundation

/// One model a provider lists.
public struct ModelInfo: Codable, Sendable, Equatable, Identifiable {
    /// The provider's id for the model.
    public let id: String
    /// The provider's display name; without one, `ModelNames.display(id)`.
    public let name: String
    public let created: Date?
    /// The most output tokens the model takes (Anthropic's `max_tokens`); nil when the provider does not say.
    public let maxOutput: Int?

    public init(id: String, name: String? = nil, created: Date? = nil, maxOutput: Int? = nil) {
        self.id = id
        self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? ModelNames.display(id)
        self.created = created
        self.maxOutput = maxOutput
    }
}

/// What a stored model value asks for.
public enum ModelSelection: Equatable, Sendable {
    /// Empty: the CLI's own default, no model flag.
    case standard
    /// A family name ("opus"): its newest model.
    case family(String)
    /// A full id, kept as it is.
    case pinned(String)
}

/// What the model menus offer, built from one source for every surface (settings card, provider chooser, chat chip).
public struct ModelMenuModel: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        /// The value stored when the row is chosen.
        public let id: String
        public let title: String
        /// "now 5.5" next to a family, "unavailable" next to a model the provider no longer lists.
        public let note: String?
        public let selected: Bool

        public init(id: String, title: String, note: String? = nil, selected: Bool) {
            self.id = id
            self.title = title
            self.note = note
            self.selected = selected
        }
    }

    /// "Always the newest": one row per family.
    public let newest: [Row]
    /// "A specific version": the provider's list, newest first.
    public let versions: [Row]
    /// "Default" on the CLIs.
    public let standard: Row?
    /// "Other…": a typed value. Selected when no other row holds the stored value; `id` is that value then.
    public let other: Row
    /// The label of the menu itself.
    public let title: String

    public var rows: [Row] { newest + versions + [standard].compactMap { $0 } + [other] }
}

/// Model choice without version constants: a stored value is a family or a full id, a family resolves against the
/// provider's live list when an answer goes out, and the CLIs take family names as aliases. Pure; no I/O.
public enum ModelCatalog {
    public struct Family: Equatable, Sendable {
        public let name: String
        /// The family's newest model in the provider's list; nil where nothing is listed (the CLIs, before a fetch).
        public let newest: ModelInfo?
    }

    public enum Resolution: Equatable, Sendable {
        /// No model flag: the CLI's own default.
        case flagless
        /// Passed to the CLI as it is, which resolves aliases itself.
        case alias(String)
        /// The id the request carries.
        case id(String)
        /// A family the provider's list does not have.
        case unknownFamily(String)
        /// A family and no list yet: fetch it first.
        case needsList
    }

    /// Family names and their order; no versions. Families the live list adds go after these.
    public static let seed = ["fable", "opus", "sonnet", "haiku"]

    /// Providers where an all-lowercase value is a family; everywhere else a value is always an id.
    static let familyKinds: Set<ProviderKind> = [.claudeCLI, .anthropic, .openRouter]

    /// A family name is lowercase letters only (`opus`); anything else is a full id.
    public static func isFamilyName(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { ("a"..."z").contains($0) }
    }

    public static func selection(stored: String, kind: ProviderKind) -> ModelSelection {
        let value = stored.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return .standard }
        return familyKinds.contains(kind) && isFamilyName(value) ? .family(value) : .pinned(value)
    }

    /// The family of a Claude id: the first all-letter token after `claude-`, numbers and dates skipped, with `.` and
    /// `-` both separators. OpenRouter's `anthropic/` prefix is dropped and a `:variant` suffix ignored. Ids that
    /// are not Claude's have no family.
    public static func family(of id: String) -> String? {
        let base = bare(id)
        guard base.hasPrefix("claude-") else { return nil }
        return tokens(of: base).first { isFamilyName(String($0)) }.map(String.init)
    }

    /// The families in `models`, newest model each: the seed order first, then families only the list has, by their
    /// newest model. The CLIs list nothing, so they get the seed; so do the APIs before their list arrives.
    public static func families(in models: [ModelInfo], kind: ProviderKind) -> [Family] {
        switch kind {
        case .claudeCLI:
            return seed.map { Family(name: $0, newest: nil) }
        case .anthropic, .openRouter:
            guard !models.isEmpty else { return seed.map { Family(name: $0, newest: nil) } }
            var newest: [String: ModelInfo] = [:]
            for model in models where !isVariant(model.id) {
                if kind == .openRouter, !model.id.hasPrefix("anthropic/") { continue }
                guard let name = family(of: model.id) else { continue }
                if let current = newest[name], !isNewer(model, than: current) { continue }
                newest[name] = model
            }
            let listed = seed.filter { newest[$0] != nil }
            let added = newest.filter { !seed.contains($0.key) }.sorted { isNewer($0.value, than: $1.value) }.map(\.key)
            return (listed + added).map { Family(name: $0, newest: newest[$0]) }
        default:
            return []
        }
    }

    /// What goes out for a stored value. The CLIs take every value as it is; the APIs resolve a family to its newest
    /// listed id at send time.
    public static func resolve(_ stored: String, kind: ProviderKind, models: [ModelInfo]) -> Resolution {
        let value = stored.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return .flagless }
        if kind.isCLI { return .alias(value) }
        guard case .family(let name) = selection(stored: value, kind: kind) else { return .id(value) }
        guard !models.isEmpty else { return .needsList }
        if let newest = families(in: models, kind: kind).first(where: { $0.name == name })?.newest {
            return .id(newest.id)
        }
        return .unknownFamily(name)
    }

    /// The rows every model picker shows. `lastResolved` is this provider's own (family → the id that last answered).
    public static func menu(
        kind: ProviderKind, models: [ModelInfo], stored: String, lastResolved: [String: String]
    ) -> ModelMenuModel {
        let value = stored.trimmingCharacters(in: .whitespaces)
        let listed = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var newest: [ModelMenuModel.Row] = []
        switch kind {
        case .claudeCLI:
            let learned = lastResolved.keys.filter { isFamilyName($0) && !seed.contains($0) }.sorted()
            newest = (seed + learned).map { name in
                .init(
                    id: name, title: title(ofFamily: name), note: lastResolved[name].flatMap(nowNote),
                    selected: value == name)
            }
        case .anthropic, .openRouter:
            newest = families(in: models, kind: kind).map { family in
                .init(
                    id: family.name, title: title(ofFamily: family.name),
                    note: family.newest.flatMap { nowNote($0.id) },
                    selected: value == family.name)
            }
            if case .family(let name) = selection(stored: value, kind: kind), !newest.contains(where: { $0.id == name })
            {
                newest.append(.init(id: name, title: title(ofFamily: name), note: "unavailable", selected: true))
            }
        default:
            break
        }

        var versions: [ModelMenuModel.Row] = []
        if !kind.isCLI {
            let chat = kind == .openAI ? models.filter { isOpenAIChatModel($0.id) } : models
            let ordered = chat.enumerated().sorted { a, b in
                switch (a.element.created, b.element.created) {
                case (let x?, let y?) where x != y: x > y
                default: a.offset < b.offset
                }
            }.map(\.element)
            versions = ordered.map { .init(id: $0.id, title: $0.name, selected: $0.id == value) }
            if case .pinned(let id) = selection(stored: value, kind: kind), listed[id] == nil {
                versions.append(
                    .init(
                        id: id, title: ModelNames.display(id), note: models.isEmpty ? nil : "unavailable",
                        selected: true))
            }
        }

        let standard: ModelMenuModel.Row? =
            kind.isCLI ? .init(id: "", title: "Default", selected: value.isEmpty) : nil
        let shown = newest.contains { $0.selected } || versions.contains { $0.selected } || value.isEmpty
        let other = ModelMenuModel.Row(
            id: shown ? "" : value, title: "Other…", note: shown ? nil : value, selected: !shown)

        let label: String
        switch selection(stored: value, kind: kind) {
        case .standard: label = kind.isCLI ? "Default" : "Choose a model"
        case .family(let name) where newest.contains(where: { $0.id == name }): label = title(ofFamily: name)
        case .family(let name), .pinned(let name): label = listed[name]?.name ?? ModelNames.display(name)
        }
        return ModelMenuModel(newest: newest, versions: versions, standard: standard, other: other, title: label)
    }

    /// OpenAI lists everything it serves; only its chat models belong in a model menu.
    static func isOpenAIChatModel(_ id: String) -> Bool {
        guard id.hasPrefix("gpt-") else { return false }
        let other = [
            "audio", "realtime", "transcribe", "tts", "image", "search", "instruct", "embedding", "moderation",
        ]
        return !other.contains { id.contains($0) } && !id.contains(":")
    }

    /// Whether a provider can answer without a visit to Settings: a CLI has a command, a key provider has its key, a
    /// custom server has an address (its key is optional), and the local servers have a default address.
    public static func isSetUp(_ kind: ProviderKind, settings: AISettings, hasKey: Bool) -> Bool {
        func filled(_ value: String?) -> Bool { !(value ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        switch kind {
        case .claudeCLI, .codexCLI: return filled(settings.commands[kind] ?? kind.defaultCommand)
        case .anthropic, .openAI, .openRouter: return hasKey
        case .custom: return filled(settings.baseURLs[kind] ?? kind.defaultBaseURL)
        case .ollama, .lmStudio: return true
        }
    }

    // MARK: Choosing by itself

    /// The family Nab writes by itself, only on the Anthropic API and OpenRouter: opus when the list has it, else the
    /// first seed family it has. Nil elsewhere and before a list arrives; the other providers wait for a choice.
    public static func automaticFamily(kind: ProviderKind, models: [ModelInfo]) -> String? {
        guard kind == .anthropic || kind == .openRouter, !models.isEmpty else { return nil }
        let listed = Set(families(in: models, kind: kind).filter { $0.newest != nil }.map(\.name))
        return listed.contains("opus") ? "opus" : seed.first(where: listed.contains)
    }

    public struct Replacement: Equatable, Sendable {
        public let model: String
        /// The chat line that says why; nil when nothing had been chosen.
        public let note: String?
    }

    /// What replaces the stored value by itself: a family when nothing is stored, or when the stored family is not on
    /// the account (with a note for the chat). Nil leaves the choice alone.
    public static func replacement(stored: String, kind: ProviderKind, models: [ModelInfo]) -> Replacement? {
        guard let family = automaticFamily(kind: kind, models: models) else { return nil }
        let value = stored.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return Replacement(model: family, note: nil) }
        guard case .unknownFamily(let name) = resolve(value, kind: kind, models: models) else { return nil }
        return Replacement(
            model: family,
            note: "\(title(ofFamily: name)) isn't available on this account. Using \(title(ofFamily: family)).")
    }

    // MARK: Migration

    /// The fixed lists of 0.2.0 and before. Those builds had no family choice, so these ids meant "the current model
    /// of that family" rather than a deliberate pin; they become the family once (`migrated`).
    static let previousFixedIDs: [String: String] = [
        "claude-opus-5-5": "opus", "claude-sonnet-5-5": "sonnet", "claude-haiku-5-5": "haiku",
        "claude-fable-5-1": "fable",
    ]

    /// The family an old fixed id becomes, for the three providers that offered them; nil leaves the value alone.
    public static func migrated(_ stored: String, kind: ProviderKind) -> String? {
        switch kind {
        case .claudeCLI, .anthropic: previousFixedIDs[stored]
        case .openRouter: stored.hasPrefix("anthropic/") ? previousFixedIDs[String(stored.dropFirst(10))] : nil
        default: nil
        }
    }

    /// Every provider's stored model, old fixed ids turned into families.
    public static func migrate(_ models: [ProviderKind: String]) -> [ProviderKind: String] {
        models.reduce(into: models) { result, entry in
            if let family = migrated(entry.value, kind: entry.key) { result[entry.key] = family }
        }
    }

    // MARK: Ordering

    /// Whether `a` is a newer model than `b`: the later `created`; with no dates or equal ones, the higher version
    /// numbers (5-10 after 5-9); with equal numbers, the undated id is newer than a dated one, a later date than an earlier.
    static func isNewer(_ a: ModelInfo, than b: ModelInfo) -> Bool {
        if let x = a.created, let y = b.created, x != y { return x > y }
        let (va, vb) = (version(of: a.id), version(of: b.id))
        if va.numbers != vb.numbers { return vb.numbers.lexicographicallyPrecedes(va.numbers) }
        switch (va.date, vb.date) {
        case (nil, _?): return true
        case (let x?, let y?): return x > y
        default: return false
        }
    }

    /// The version numbers of an id and its date suffix (eight digits), if any.
    static func version(of id: String) -> (numbers: [Int], date: Int?) {
        let base = bare(id)
        guard base.hasPrefix("claude-") else { return ([], nil) }
        var numbers: [Int] = []
        var date: Int?
        for token in tokens(of: base) where token.allSatisfy(\.isNumber) {
            if token.count == 8 { date = Int(token) } else if let number = Int(token) { numbers.append(number) }
        }
        return (numbers, date)
    }

    /// "now 5.5" for the id a family resolves to; nil when the id has no version numbers.
    static func nowNote(_ id: String) -> String? {
        let numbers = version(of: id).numbers
        return numbers.isEmpty ? nil : "now " + numbers.map(String.init).joined(separator: ".")
    }

    static func title(ofFamily name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    /// OpenRouter's variants (`:thinking`, `:beta`, `:free`) are never a family's newest.
    static func isVariant(_ id: String) -> Bool { id.contains(":") }

    private static func bare(_ id: String) -> String {
        var rest = Substring(id.trimmingCharacters(in: .whitespaces))
        if rest.hasPrefix("anthropic/") { rest = rest.dropFirst("anthropic/".count) }
        if let colon = rest.firstIndex(of: ":") { rest = rest[..<colon] }
        return String(rest)
    }

    private static func tokens(of base: String) -> [Substring] {
        base.dropFirst("claude-".count).split { $0 == "-" || $0 == "." }
    }
}
