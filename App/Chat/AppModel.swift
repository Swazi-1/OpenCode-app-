import Observation
import SwiftUI
import UIKit

/// The connection, the chat list, and what there is to choose from.
@MainActor
@Observable
final class AppModel {
    enum Link: Equatable { case connecting, online, offline(String), refused(String) }

    let server: Server
    private(set) var link = Link.connecting
    private(set) var secure = false
    private(set) var chats: [Chat] = Cache.load("chats") ?? []
    private(set) var running: Set<String> = []
    private(set) var models: [AIModel] = Cache.load("models") ?? []
    private(set) var projects: [Project] = Cache.load("projects") ?? []
    private(set) var home: String?
    private(set) var commands: [Command] = []
    private(set) var agents: [Agent] = []
    private(set) var hasMore = false
    /// Kept on this phone. OpenCode itself has no pins.
    private(set) var pinned: [Chat] = Cache.load("pinned") ?? [] { didSet { Cache.save(pinned, "pinned") } }
    /// Found by searching. nil while there is no search.
    private(set) var found: [Chat]?
    private(set) var current: ChatModel! = nil { didSet { keep(oldValue) } }
    var problem: String?

    /// The model for new chats: the last one picked on this phone.
    private(set) var favorite: ModelRef? { didSet { Self.store(favorite, "model") } }
    private(set) var recent: [ModelRef] { didSet { Self.store(recent, "recentModels") } }

    /// A helper that is being looked at. It is kept up to date like the open chat.
    @ObservationIgnored private weak var watched: ChatModel?
    @ObservationIgnored private(set) var api: API?
    /// The last few open chats, so going back to one is instant.
    @ObservationIgnored private var kept: [ChatModel] = []
    @ObservationIgnored private var next: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var listJob: Task<Void, Never>?
    @ObservationIgnored private var searchJob: Task<Void, Never>?
    @ObservationIgnored private var extrasFor: String??
    @ObservationIgnored private var heard = Date.distantPast
    @ObservationIgnored private var active = true

    init(server: Server) {
        self.server = server
        favorite = Self.stored("model")
        recent = Self.stored("recentModels") ?? []
        current = ChatModel(app: self, chat: nil)
    }

    private static func store<Value: Encodable>(_ value: Value, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }
    private static func stored<Value: Decodable>(_ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    // MARK: Connection

    /// Connects, listens, and connects again when the line breaks. Until the app is left.
    func start() {
        active = true
        loop?.cancel()
        loop = Task { [weak self] in
            var pause = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let api = try await self.connect()
                    pause = 1
                    try await self.listen(api)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if let problem = error as? ConnectError, problem.needsUser {
                        self.link = .refused(problem.localizedDescription)
                        return
                    }
                    self.link = .offline(error.localizedDescription)
                }
                try? await Task.sleep(for: .seconds(pause))
                pause = min(pause * 2, 15)
            }
        }
    }

    func pause() {
        active = false
        loop?.cancel()
        loop = nil
    }

    /// The network changed. A line that still works is left alone.
    func recheck() {
        guard active, link != .online || Date.now.timeIntervalSince(heard) > 5 else { return }
        start()
    }

    private func connect() async throws -> API {
        guard let password = Keychain.password else { throw ConnectError.wrongPassword }
        if link != .online { link = .connecting }
        let login = Login(username: server.username, password: password), pass = Keychain.outside
        let found = try await Connection.open(server, login: login, pass: pass, current: api?.base)
        try Task.checkCancellation()
        let api = API(base: found.url, login: login, key: found.url == pass?.url ? pass?.key : nil)
        self.api = api
        secure = found.url.scheme == "https"
        // Get the outside key if there is none yet, or a changed outside address.
        if found.url == server.home {
            let home = server.home, name = UIDevice.current.model
            Task { if let new = await Connection.pair(home, login: login, old: pass, name: name), new != pass { Keychain.outside = new } }
        }
        return api
    }

    private func listen(_ api: API) async throws {
        for try await event in api.live() {
            heard = .now
            if event.type == "server.connected" {
                link = .online
                // Whatever happened in between is read now. Listening came first, so nothing falls through.
                Task { await self.refresh() }
                current.reload()
                watched?.reload()
            } else {
                take(event)
            }
        }
    }

    // MARK: What the server reports

    private func take(_ event: LiveEvent) {
        guard let id = event.chat else { return }
        if id == current.chat?.id { current.take(event) }
        if let watched, id == watched.chat?.id { watched.take(event) }
        if event.type == "session.created", event.data["parentID"].text == current.chat?.id { current.loadHelpers() }
        switch event.type {
        case "session.execution.started", "session.step.started": running.insert(id)
        case "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted":
            running.remove(id)
            if id == current.chat?.id { UINotificationFeedbackGenerator().notificationOccurred(event.type.hasSuffix("failed") ? .error : .success) }
            Task { await self.finished(id) }
        case "session.renamed": change(id) { $0.title = event.data["title"].text }
        case "session.model.selected": change(id) { $0.model = ModelRef(json: event.data["model"]) }
        case "session.agent.selected": change(id) { $0.agent = event.data["agent"].text }
        case "session.viewed": change(id) { $0.viewed = event.data["idle"].double }
        case "session.deleted", "session.archived": remove(id)
        case "session.created" where event.data["parentID"].isNull, "session.unarchived", "session.moved": refreshSoon()
        case "session.inbox.enqueued": change(id) { $0.updated = max($0.updated, event.created) }
        default: break
        }
    }

    private func finished(_ id: String) async {
        guard let api, var chat = try? await api.chat(id) else { return }
        if active, id == current.chat?.id, chat.isUnread, let idle = chat.idle {
            try? await api.viewed(id, idle: idle)
            chat.viewed = idle
        }
        put(chat)
    }

    // MARK: Chats

    private func refresh() async {
        guard let api else { return }
        async let page = api.chats()
        async let busy = api.running()
        async let folders = api.projects()
        if let page = try? await page {
            // Pages that were scrolled to stay.
            let fresh = Set(page.items.map(\.id)), oldest = page.items.map(\.updated).min() ?? 0
            chats = sorted(page.items + (next == nil ? [] : chats.filter { !fresh.contains($0.id) && $0.updated < oldest }))
            if next == nil || !hasMore {
                next = page.next
                hasMore = page.next != nil && page.items.count >= 50
            }
            Cache.save(Array(chats.prefix(50)), "chats")
        }
        if let busy = try? await busy {
            running = busy
            current.running(busy)
        }
        if let folders = try? await folders {
            projects = folders
            Cache.save(folders, "projects")
        }
        if home == nil { home = try? await api.home() }
        for chat in pinned where !chats.contains(where: { $0.id == chat.id }) {
            do {
                if let fresh = try await api.chat(chat.id), !fresh.isArchived { change(chat.id) { $0 = fresh } } else { pinned.removeAll { $0.id == chat.id } }
            } catch APIError.server(status: 404, message: _) {
                pinned.removeAll { $0.id == chat.id }
            } catch {}
        }
        await loadExtras(force: true)
    }

    private func refreshSoon() {
        listJob?.cancel()
        listJob = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let page = try? await self.api?.chats() else { return }
            for chat in page.items { self.put(chat, sort: false) }
            self.chats = self.sorted(self.chats)
        }
    }

    func loadMore() async {
        guard hasMore, let cursor = next, let page = try? await api?.chats(cursor: cursor), cursor == next else { return }
        let known = Set(chats.map(\.id))
        chats = sorted(chats + page.items.filter { !known.contains($0.id) })
        next = page.next
        hasMore = page.next != nil && !page.items.isEmpty
    }

    func search(_ text: String) {
        searchJob?.cancel()
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            found = nil
            return
        }
        found = chats.filter { $0.name.localizedCaseInsensitiveContains(text) }
        searchJob = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let page = try? await self.api?.chats(search: text), !Task.isCancelled else { return }
            self.found = self.sorted(page.items)
        }
    }

    private func sorted(_ list: [Chat]) -> [Chat] { list.filter { !$0.isHelper && !$0.isArchived }.sorted { $0.updated > $1.updated } }

    func put(_ chat: Chat, sort: Bool = true) {
        guard !chat.isHelper, !chat.isArchived else { return }
        if let place = chats.firstIndex(where: { $0.id == chat.id }) { chats[place] = chat } else { chats.append(chat) }
        if sort { chats = sorted(chats) }
        if let place = pinned.firstIndex(where: { $0.id == chat.id }), pinned[place] != chat { pinned[place] = chat }
        if current.chat?.id == chat.id { current.chat = chat }
    }

    private func change(_ id: String, _ edit: (inout Chat) -> Void) {
        if let place = chats.firstIndex(where: { $0.id == id }) { edit(&chats[place]) }
        if let place = found?.firstIndex(where: { $0.id == id }) { edit(&found![place]) }
        if let place = pinned.firstIndex(where: { $0.id == id }) { edit(&pinned[place]) }
        if current.chat?.id == id { edit(&current.chat!) }
    }

    private func remove(_ id: String) {
        chats.removeAll { $0.id == id }
        found?.removeAll { $0.id == id }
        if pinned.contains(where: { $0.id == id }) { pinned.removeAll { $0.id == id } }
        if current.chat?.id == id { newChat() }
        kept.removeAll { $0.chat?.id == id }
    }

    func open(_ chat: Chat) {
        guard chat.id != current.chat?.id else { return }
        if let known = kept.first(where: { $0.chat?.id == chat.id }) {
            known.chat = chat
            current = known
        } else {
            current = ChatModel(app: self, chat: chat)
        }
        current.running(running)
        current.reload()
        Task {
            await loadExtras()
            if chat.isUnread, let idle = chat.idle, !running.contains(chat.id) {
                try? await api?.viewed(chat.id, idle: idle)
                change(chat.id) { $0.viewed = idle }
            }
        }
    }

    private func keep(_ old: ChatModel?) {
        guard let old, old !== current, let id = old.chat?.id else { return }
        kept = Array(([old] + kept.filter { $0.chat?.id != id && $0 !== current }).prefix(6))
    }

    func newChat(in directory: String? = nil) {
        let folder = directory ?? current.folder
        current = ChatModel(app: self, chat: nil)
        current.folder = folder
        Task { await loadExtras() }
    }

    func isPinned(_ chat: Chat) -> Bool { pinned.contains { $0.id == chat.id } }
    func pin(_ chat: Chat) { if isPinned(chat) { pinned.removeAll { $0.id == chat.id } } else { pinned.append(chat) } }

    /// Looks at a helper. nil when its page closes.
    func watch(_ helper: ChatModel?) {
        watched = helper
        helper?.running(running)
        helper?.reload()
    }

    func rename(_ chat: Chat, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        attempt { api in
            try await api.rename(chat.id, title)
            self.change(chat.id) { $0.title = title }
        }
    }

    func archive(_ chat: Chat) { attempt { try await $0.archive(chat.id); self.remove(chat.id) } }
    func delete(_ chat: Chat) { attempt { try await $0.delete(chat.id); self.remove(chat.id) } }

    /// Does one thing on the server, and says so when it doesn't work.
    func attempt(_ job: @escaping @MainActor (API) async throws -> Void) {
        Task {
            do {
                guard let api else { throw APIError.offline }
                try await job(api)
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    // MARK: Models and commands

    /// They can differ from folder to folder.
    func loadExtras(force: Bool = false) async {
        let folder = current.directory
        guard let api, force || extrasFor != .some(folder) else { return }
        extrasFor = .some(folder)
        async let list = api.models(folder)
        async let names = api.commands(folder)
        async let preset = api.defaultModel(folder)
        async let ways = try? api.agents(folder)
        let found = (try? await list, try? await names, (try? await preset) ?? nil)
        let agents = await ways
        guard folder == current.directory else { return }
        if let agents { self.agents = agents }
        if let list = found.0, !list.isEmpty {
            models = list
            Cache.save(list, "models")
        }
        if let names = found.1 { commands = names }
        if favorite == nil || (!models.isEmpty && !models.contains { $0.ref.same(as: favorite) }) { favorite = found.2 ?? models.first?.ref }
        if found.0 == nil { extrasFor = nil }
    }

    func model(_ ref: ModelRef?) -> AIModel? { ref.flatMap { ref in models.first { $0.ref.same(as: ref) } } }

    func picked(_ ref: ModelRef) {
        favorite = ref
        recent = Array(([ref] + recent.filter { !$0.same(as: ref) }).prefix(4))
    }
}
