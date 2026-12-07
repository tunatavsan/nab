import AppKit
import NabAI
import NabCore
import Observation

/// Conversations about videos. "Summarize" is the first question of a chat; follow-ups continue it
/// with the same transcripts in context. One chat per video, or per set of videos asked about together.
@MainActor
@Observable
final class Assistant {
    var settings: AISettings {
        didSet { if settings != oldValue, persistsSettings { settings.save() } }
    }
    /// Every chat, newest first, for the home page and search. Loaded at launch.
    private(set) var conversations: [Conversation] = []
    /// Changes while an answer streams do not reindex (see `reindex`), so Home and search redraw on a new,
    /// finished or cleared chat instead of at 30 Hz; a chat view reads its live text through `conversation(_:)`.
    private var byID: [String: Conversation] = [:]
    @ObservationIgnored let previewCache = ChatPreviewCache()
    /// The clock a held question measures its wait with; tests and previews may replace it.
    @ObservationIgnored var clock: () -> ContinuousClock.Instant = { .now }
    private(set) var streaming: Set<String> = [] {
        didSet { logStatus() }
    }
    /// Chats whose last answer ended while no surface showed them (T2.2); in memory only. A failed answer counts.
    private(set) var unseen: Set<String> = [] {
        didSet { logStatus() }
    }
    /// Whether a surface shows the chat now: the Ask window on it, or its page in the library. Set by the app delegate.
    @ObservationIgnored var isShown: (String) -> Bool = { _ in false }
    /// An answer of the chat ended (failed or not); the rack's answer card follows it. Set by the app delegate.
    @ObservationIgnored var answerEnded: (String, Bool) -> Void = { _, _ in }
    /// A chat's answer left the unseen list (a surface showed it or its card was dismissed); the rack's card for it goes.
    @ObservationIgnored var seen: (String) -> Void = { _ in }
    /// Questions typed while their record was still being read, by chat. They go out by themselves when the capture
    /// arrives, even if the window that took them is gone; kept in memory only.
    private(set) var waiting: [String: ChatMessage] = [:]
    /// Opens the settings page of the library window; set by the app delegate.
    @ObservationIgnored var openSettings: () -> Void = {}
    /// The providers' model lists (`models.json` in the data folder): the menus read them and a family resolves
    /// against them when an answer goes out.
    let modelStore = ModelStore(
        file: LibraryStore.defaultFolder.deletingLastPathComponent().appending(path: "models.json"),
        fetch: Assistant.modelFetch())

    /// The app's assistant, for views that are placed without being handed one (the provider chooser).
    @ObservationIgnored static weak var main: Assistant?

    private let center: CaptureCenter
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var keyCache: [ProviderKind: String] = [:]
    private var keyRevision = 0
    /// Chat writes, one after another, so a late partial save can never overwrite the finished chat.
    @ObservationIgnored private var saves: Task<Void, Never>?
    /// Chats that left memory wait here for `PendingRemoval.grace` before their files leave the disk, so Undo can
    /// bring them back (T4.6). Keyed by chat id.
    @ObservationIgnored private let removals = RemovalQueue<Conversation>()
    /// The group of the last "Clear chat", the one `undoClear` takes back.
    @ObservationIgnored private var lastClear: Int?
    /// The most often a streaming answer is written to disk.
    private static let saveInterval: Duration = .seconds(2)
    /// False while a debug fixture provides the provider: nothing the run changes is saved.
    @ObservationIgnored private var persistsSettings = true

    init(center: CaptureCenter) {
        self.center = center
        settings = AISettings.load()
        #if DEBUG
            // Debug builds only: `NAB_AI_FIXTURE=<provider>` makes that provider the active one in memory and saves
            // nothing for the whole run; `lmStudio` with no model takes `fake-model`, the stand-in server's.
            if let raw = ProcessInfo.processInfo.environment["NAB_AI_FIXTURE"], let kind = ProviderKind(rawValue: raw) {
                persistsSettings = false
                settings.kind = kind
                if kind == .lmStudio, settings.model.isEmpty { settings.model = "fake-model" }
                // `NAB_AI_FIXTURE_KEY` stands in for the provider's key, in memory only: the keychain is not read.
                if let key = ProcessInfo.processInfo.environment["NAB_AI_FIXTURE_KEY"], kind.usesKey {
                    keyCache[kind] = key
                }
            }
        #endif
        center.onRemove = { [weak self] ids in self?.entriesRemoved(ids) }
        center.onRestore = { [weak self] ids in self?.entriesRestored(ids) }
        center.onUndoClear = { [weak self] in self?.undoClear() }
        removals.onDue = { [weak self] groups in self?.removalsDue(groups) }
        center.isAnswering = { [weak self] in self?.streaming.isEmpty == false }
        Self.main = self
        Task { [weak self, store = center.store] in
            let saved = await store.allConversations()
            guard let self else { return }
            for chat in saved where byID[chat.id] == nil { byID[chat.id] = chat }
            reindex()
        }
    }

    /// Chats with messages, newest first; empty drafts stay out of the index. Called when the set of chats or a
    /// finished message changes: a new chat, load, regenerate, clear and complete; never for a streamed chunk.
    private func reindex() {
        conversations = byID.values.filter { !$0.messages.isEmpty }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Previews of `conversations`, built only for chats that changed since the last call.
    func previews(entries: [Entry]) -> [ChatPreview] {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return previewCache.previews(
            for: conversations, titleOf: { byID[$0]?.title }, tallyOf: { Tally($0.compactMap { byID[$0] }) })
    }

    // MARK: Provider

    var client: AIClient {
        let key = settings.kind.usesKey ? key(for: settings.kind) : nil
        return AIClient(settings: settings, apiKey: key, models: modelStore.source(for: settings, apiKey: key))
    }

    /// An answer is coming from `model`: the answer's label says so, and a family choice remembers it for the menus.
    private func answering(_ model: String, conversation id: String, answer: UUID, asked: AISettings) {
        update(id, answer) { $0.model = model }
        if case .family(let family) = ModelCatalog.selection(stored: asked.model, kind: asked.kind) {
            modelStore.recordAnswer(kind: asked.kind, family: family, id: model)
        }
    }

    /// Read once from the keychain, then from memory, so views can check it on every render.
    func key(for kind: ProviderKind) -> String {
        // Reading this registers an observation dependency, so views re-read the key after `setKey` bumps it.
        _ = keyRevision
        if let cached = keyCache[kind] { return cached }
        let value = Keychain.key(for: kind) ?? ""
        keyCache[kind] = value
        return value
    }

    /// Fetches the active provider's model list (only when older than a day with `ifStale`). When nothing is chosen
    /// yet on the Anthropic API or OpenRouter, a family is written by itself (`ModelCatalog.replacement`); nowhere else.
    func refreshModels(ifStale: Bool = false) async {
        let asked = settings
        let key = asked.kind.usesKey ? key(for: asked.kind) : nil
        if ifStale {
            await modelStore.refreshIfStale(asked, apiKey: key)
        } else {
            await modelStore.refresh(asked, apiKey: key)
        }
        guard settings.kind == asked.kind,
            let replacement = ModelCatalog.replacement(
                stored: settings.model, kind: asked.kind, models: modelStore.models(asked.kind)),
            replacement.note == nil
        else { return }
        settings.model = replacement.model
    }

    /// Debug builds only: `NAB_MODELS_FIXTURE=<json>` answers the fetch of the providers it names (a map of
    /// provider → `ModelInfo` list, dates in ISO 8601) without a key or the network; other providers fetch as usual.
    private static func modelFetch() -> ModelStore.Fetch {
        #if DEBUG
            if let path = ProcessInfo.processInfo.environment["NAB_MODELS_FIXTURE"], !path.isEmpty {
                let live = ModelStore.live()
                return { settings, key in
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let fixture = try decoder.decode(
                        [String: [ModelInfo]].self, from: Data(contentsOf: URL(filePath: path)))
                    if let models = fixture[settings.kind.rawValue] { return models }
                    return try await live(settings, key)
                }
            }
        #endif
        return ModelStore.live()
    }

    func setKey(_ value: String, for kind: ProviderKind) throws {
        try Keychain.setKey(value, for: kind)
        keyCache[kind] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        keyRevision += 1
    }

    // MARK: Conversations

    func conversation(_ entryIDs: [String]) -> Conversation? { byID[Conversation.id(for: entryIDs)] }
    /// The records a chat is about, by the chat's id.
    func entryIDs(ofChat chat: String) -> [String]? { byID[chat]?.entryIDs }

    /// A surface shows the chat: its answer is seen.
    func markSeen(_ chat: String) {
        guard unseen.contains(chat) else { return }
        unseen.remove(chat)
        seen(chat)
    }

    /// Chats with an answer being written, newest first.
    var writing: [String] { newestFirst(streaming) }
    /// Chats with an answer nobody has seen yet, newest first.
    var unseenChats: [String] { newestFirst(unseen) }

    private func newestFirst(_ chats: Set<String>) -> [String] {
        chats.sorted { (byID[$0]?.updatedAt ?? .distantPast, $0) > (byID[$1]?.updatedAt ?? .distantPast, $1) }
    }

    /// `status=working|unseen|idle` for scripted runs: an answer being written comes first.
    private func logStatus() {
        UIProbe.state("status", "=\(!streaming.isEmpty ? "working" : unseen.isEmpty ? "idle" : "unseen")")
    }
    func isStreaming(_ entryIDs: [String]) -> Bool { streaming.contains(Conversation.id(for: entryIDs)) }
    /// How many of these records have a transcript to read.
    func transcriptCount(_ entryIDs: [String]) -> Int {
        entryIDs.count { center.entry($0)?.capture?.transcript != nil }
    }
    /// An answer is being written or a question is held: quitting now would lose it (A-10).
    var hasPendingWork: Bool { !streaming.isEmpty || !waiting.isEmpty }
    func isWaiting(_ entryIDs: [String]) -> Bool { waiting[Conversation.id(for: entryIDs)] != nil }
    /// The question held for a record still being read, as typed; nil when none is held and for a held summary (its
    /// text is the long instruction, not something the user wrote).
    func waitingQuestion(_ entryIDs: [String]) -> String? {
        guard let held = waiting[Conversation.id(for: entryIDs)], !held.isSummaryRequest else { return nil }
        return held.text
    }

    /// Loads a saved chat the first time its videos are shown.
    func load(_ entryIDs: [String]) async {
        let id = Conversation.id(for: entryIDs)
        guard byID[id] == nil, let saved = await center.store.conversation(id), byID[id] == nil else {
            return
        }
        byID[id] = saved
        reindex()
    }

    /// Whether a summary should first ask which AI to use: the user never chose one, or the chosen one cannot answer.
    var needsProviderChoice: Bool { !AISettings.isSaved || client.problem != nil }

    /// Starts the summary question. A provider that cannot answer is the caller's to handle (see
    /// `needsProviderChoice`); nothing opens here.
    @discardableResult
    func summarize(_ entryIDs: [String]) -> Bool {
        send(
            ChatMessage(role: .user, text: settings.resolvedSummaryPrompt, isSummaryRequest: true), to: entryIDs,
            opensSettings: false)
    }

    /// Summarizes unless the chat already has one; for buttons that mean "show me what this is about".
    func summarizeIfNew(_ entryIDs: [String]) async {
        await load(entryIDs)
        if conversation(entryIDs)?.messages.isEmpty ?? true { summarize(entryIDs) }
    }

    /// Returns whether the question went out; it does not when the provider still needs setting up.
    @discardableResult
    func ask(_ text: String, about entryIDs: [String]) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return send(ChatMessage(role: .user, text: text), to: entryIDs)
    }

    /// Asks the last question again, replacing its answer.
    func regenerate(_ entryIDs: [String]) {
        let id = Conversation.id(for: entryIDs)
        guard var conversation = byID[id], !streaming.contains(id),
            let index = conversation.messages.lastIndex(where: { $0.role == .user })
        else { return }
        let question = conversation.messages[index]
        conversation.messages.removeSubrange(index...)
        byID[id] = conversation
        reindex()
        send(ChatMessage(role: .user, text: question.text, isSummaryRequest: question.isSummaryRequest), to: entryIDs)
    }

    /// Videos left the library: chats left with no video stop streaming and are dropped from memory at once, and from
    /// disk when the wait for Undo ends, so a finishing answer cannot write them back. A chat that still has a video in
    /// the library is kept.
    private func entriesRemoved(_ removed: Set<String>) {
        let remaining = Set(center.entries.map(\.id))
        let gone = Conversation.ids(about: removed, keeping: remaining, in: byID.values)
        guard !gone.isEmpty else { return }
        var leaving: [String: Conversation] = [:]
        for id in gone {
            if let chat = byID[id] { leaving[id] = stoppedIfStreaming(chat) }
            tasks[id]?.cancel()
            tasks[id] = nil
            streaming.remove(id)
            waiting[id] = nil
            byID[id] = nil
            markSeen(id)
        }
        reindex()
        removals.plan(leaving)
    }

    /// The records are back: the chats about them are too.
    private func entriesRestored(_ ids: Set<String>) {
        let back = removals.restore { !ids.isDisjoint(with: $0.entryIDs) }
        for (id, chat) in back where byID[id] == nil { byID[id] = chat }
        reindex()
    }

    /// A chat taken out while its answer was still being written reads as a stopped answer when it comes back.
    private func stoppedIfStreaming(_ chat: Conversation) -> Conversation {
        guard streaming.contains(chat.id), let last = chat.messages.indices.last, chat.messages[last].role == .assistant
        else { return chat }
        var copy = chat
        copy.messages[last].stopped = true
        return copy
    }

    /// The wait ran out: the chat files go from the disk.
    private func removalsDue(_ groups: [PendingRemoval<Conversation>.Group]) {
        let ids = groups.flatMap { $0.items.keys }.sorted()
        for group in groups { center.dismissUndo(chat: true, token: group.token) }
        deleteFiles(of: ids)
    }

    private func deleteFiles(of ids: [String]) {
        guard !ids.isEmpty else { return }
        let store = center.store
        let previous = saves
        saves = Task { [center] in
            await previous?.value
            do {
                for id in ids { try await store.deleteConversation(id) }
            } catch {
                center.report(error, while: "removing chats")
            }
        }
        for id in ids { UIProbe.log("pending remove=\(id) state=done") }
    }

    /// Quitting: chats that still wait are deleted now, and this returns when the disk has it.
    func flushRemovals() async {
        let groups = removals.flush()
        for group in groups { center.dismissUndo(chat: true, token: group.token) }
        deleteFiles(of: groups.flatMap { $0.items.keys }.sorted())
        await saves?.value
    }

    var hasPendingRemovals: Bool { !removals.isEmpty }

    /// Stops the answer being written, and cancels a question still held for its record. A held question's text
    /// comes back so the caller can put it in the field again; nil otherwise.
    @discardableResult
    func stop(_ entryIDs: [String]) -> String? {
        let id = Conversation.id(for: entryIDs)
        let held = waiting[id]
        if held != nil { waiting[id] = nil }
        tasks[id]?.cancel()
        guard let held, !held.isSummaryRequest else { return nil }
        return held.text
    }

    /// Empties the chat. It leaves memory at once; its file goes when the wait for `undoClear` ends, or is written
    /// over by the next question, which cancels the removal.
    func clear(_ entryIDs: [String]) {
        let id = Conversation.id(for: entryIDs)
        tasks[id]?.cancel()
        markSeen(id)
        let old = byID[id]
        byID[id] = Conversation(entryIDs: entryIDs)
        reindex()
        guard let old, !old.messages.isEmpty, let token = removals.plan([id: stoppedIfStreaming(old)]) else { return }
        lastClear = token
        center.offerUndo(.init(kind: .clearedChat, token: token, deadline: .now + PendingRemoval<Conversation>.grace))
        UIProbe.log("pending remove=\(id) state=waiting")
    }

    /// Brings the last cleared chat back, while its wait has not ended and nothing was written to it since.
    func undoClear() {
        guard let token = lastClear else { return }
        lastClear = nil
        center.dismissUndo(chat: true, token: token)
        guard let group = removals.undo(token) else { return }
        for (id, chat) in group.items {
            byID[id] = chat
            UIProbe.log("pending remove=\(id) state=undone")
        }
        reindex()
    }

    @discardableResult
    private func send(
        _ question: ChatMessage, to entryIDs: [String], opensSettings: Bool = true, timedOut: Bool = false
    ) -> Bool {
        let id = Conversation.id(for: entryIDs)
        guard !streaming.contains(id), waiting[id] == nil else { return false }
        let captures = entryIDs.compactMap { center.entry($0)?.capture }
        let reading = entryIDs.contains { center.entry($0)?.phase == .fetching }
        let plan = AskScope.sendPlan(
            readyCount: captures.count, reading: reading,
            failure: entryIDs.compactMap { center.entry($0)?.failure }.first, timedOut: timedOut)
        switch plan {
        case .refuse: return false
        case .fail(let reason):
            // A record that could not be read says so in the chat, whatever the provider.
            showFailure(question, for: entryIDs, reason)
            return true
        case .hold, .send: break
        }
        let client = client
        if client.problem != nil {
            if opensSettings { openSettings() }
            return false
        }
        if plan == .hold {
            hold(question, for: entryIDs)
            return true
        }

        var conversation = byID[id] ?? Conversation(entryIDs: entryIDs)
        // A family the account does not have is swapped for one it has, and the chat says so in one line (S-5).
        if let replacement = ModelCatalog.replacement(
            stored: settings.model, kind: settings.kind, models: modelStore.models(settings.kind)),
            let note = replacement.note
        {
            settings.model = replacement.model
            conversation.messages.append(ChatMessage(role: .assistant, text: note, failed: true))
        }
        let sending = self.client
        let asked = settings
        conversation.messages.append(question)
        let turns = conversation.sendable
        let answer = ChatMessage(role: .assistant, text: "", model: sending.modelLabel)
        conversation.messages.append(answer)
        byID[id] = conversation
        reindex()
        streaming.insert(id)
        // The question is on disk at once; until the answer ends the saved answer reads as stopped (A-10).
        save(conversation.writing(answer: answer.id, text: ""))
        center.noteActivity()

        // Numbered by the chat's own order, so a record that cannot be read leaves its number unused.
        let context = ChatContext.pack(
            PackNumbering.numbered(conversation.entryIDs) { self.center.entry($0)?.capture }.map {
                (number: $0.number, capture: $0.item)
            })
        tasks[id] = Task { [weak self] in
            // Answers keep streaming while Nab sits in the background.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiated, reason: "Answering a question")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var text = ""
            var failure: String?
            var lastShown = ContinuousClock.now
            var lastSaved = ContinuousClock.now
            do {
                for try await event in sending.reply(context: context, turns: turns) {
                    switch event {
                    case .model(let model):
                        self?.answering(model, conversation: id, answer: answer.id, asked: asked)
                    case .text(let chunk):
                        text += chunk
                        // Redraw at most ~30 times a second; Markdown re-layout per token is wasted work.
                        if ContinuousClock.now - lastShown > .milliseconds(33) {
                            lastShown = .now
                            self?.update(id, answer.id) { $0.text = text }
                        }
                        if ContinuousClock.now - lastSaved >= Self.saveInterval {
                            lastSaved = .now
                            self?.savePartial(id, answer.id, text)
                        }
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
            self?.complete(
                id, answerID: answer.id, text: text, failure: failure, cancelled: Task.isCancelled,
                summaryOf: question.isSummaryRequest && entryIDs.count == 1 ? entryIDs[0] : nil)
        }
        return true
    }

    /// Keeps a question until its record has been read, then sends it; a failed read puts the reason in the chat.
    private func hold(_ question: ChatMessage, for entryIDs: [String]) {
        let id = Conversation.id(for: entryIDs)
        waiting[id] = question
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            _ = await HeldWait.wait(
                reading: { entryIDs.contains { self.center.entry($0)?.phase == .fetching } },
                cancelled: { Task.isCancelled }, now: { self.clock() }, sleep: { try? await Task.sleep(for: $0) })
            self.release(id, question, entryIDs, cancelled: Task.isCancelled)
        }
    }

    private func release(_ id: String, _ question: ChatMessage, _ entryIDs: [String], cancelled: Bool) {
        waiting[id] = nil
        tasks[id] = nil
        guard !cancelled else { return }
        let ready = entryIDs.filter { center.entry($0)?.capture != nil }
        let failure = entryIDs.compactMap { center.entry($0)?.failure }.first
        switch AskScope.resolveHeld(readyCount: ready.count, failure: failure) {
        case .send:
            // A fetch still stuck after the limit does not hold the question back: it goes with what is ready, and
            // one chat line says what is missing.
            let missing = AskScope.missingRecords(
                entryIDs.map {
                    let entry = center.entry($0)
                    return (
                        id: $0, hasCapture: entry?.capture != nil, reading: entry?.phase == .fetching,
                        failed: entry?.failure != nil
                    )
                }
            ).map { center.entry($0)?.title ?? $0 }
            if !missing.isEmpty {
                var conversation = byID[id] ?? Conversation(entryIDs: entryIDs)
                conversation.messages.append(
                    ChatMessage(role: .assistant, text: AskScope.missingNote(titles: missing), failed: true))
                byID[id] = conversation
            }
            // Nothing opens in the background: a provider that cannot answer is one line in the chat.
            if !send(question, to: entryIDs, opensSettings: false, timedOut: true) {
                showFailure(question, for: entryIDs, client.problem ?? "The question could not be sent.")
            }
        case .fail(let reason):
            showFailure(question, for: entryIDs, reason)
        }
    }

    /// The question and a failed answer that says why nothing went out.
    private func showFailure(_ question: ChatMessage, for entryIDs: [String], _ reason: String) {
        let id = Conversation.id(for: entryIDs)
        var conversation = byID[id] ?? Conversation(entryIDs: entryIDs)
        conversation.messages.append(question)
        conversation.messages.append(ChatMessage(role: .assistant, text: reason, failed: true))
        conversation.updatedAt = .now
        byID[id] = conversation
        reindex()
        save(conversation)
    }

    private func save(_ conversation: Conversation) {
        // A write under the id of a chat that waits to go (a new question after "Clear chat") cancels its removal.
        if removals.write(conversation.id) {
            UIProbe.log("pending remove=\(conversation.id) state=cancelled")
            if let token = lastClear, removals.state.group(token) == nil {
                lastClear = nil
                center.dismissUndo(chat: true, token: token)
            }
        }
        let store = center.store
        let previous = saves
        saves = Task { [center] in
            await previous?.value
            do {
                try await store.save(conversation)
            } catch {
                center.report(error, while: "saving the chat")
            }
        }
    }

    /// The chat as it is now, with the answer so far marked stopped; the finished chat replaces it.
    private func savePartial(_ id: String, _ answerID: UUID, _ text: String) {
        // Not after the chat was cleared or removed under the answer: that would write over the wait for Undo.
        guard let conversation = byID[id], streaming.contains(id),
            conversation.messages.contains(where: { $0.id == answerID })
        else { return }
        save(conversation.writing(answer: answerID, text: text))
    }

    private func update(_ id: String, _ messageID: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let index = byID[id]?.messages.firstIndex(where: { $0.id == messageID }) else { return }
        change(&byID[id]!.messages[index])
    }

    private func complete(
        _ id: String, answerID: UUID, text: String, failure: String?, cancelled: Bool, summaryOf entryID: String?
    ) {
        tasks[id] = nil
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A cancelled answer is never unseen, so it gets no card.
        let failed = cancelled || failure != nil || text.isEmpty
        // Before the stream counts as over, so the status goes from working straight to unseen.
        if !cancelled, !isShown(id) { unseen.insert(id) }
        streaming.remove(id)
        update(id, answerID) { message in
            message.stopped = cancelled ? true : nil
            if let failure, !cancelled {
                message.text = failure
                message.failed = true
            } else if text.isEmpty {
                message.text = cancelled ? "Stopped." : "The model returned an empty answer."
                message.failed = true
            } else {
                message.text = text
            }
        }
        answerEnded(id, failed)
        guard var conversation = byID[id], conversation.messages.contains(where: { $0.id == answerID }) else { return }
        conversation.updatedAt = .now
        byID[id] = conversation
        reindex()
        save(conversation)
        center.noteActivity()

        // A finished summary of one video also travels with it in copied context packs.
        if let entryID, failure == nil, !cancelled, !text.isEmpty,
            let model = conversation.messages.first(where: { $0.id == answerID })?.model
        {
            center.setAISummary(text, model: model, for: entryID)
        }
    }
}
