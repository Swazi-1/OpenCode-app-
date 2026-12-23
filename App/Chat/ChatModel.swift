import Observation
import SwiftUI

/// Which helper to show first. An empty ID is the list.
struct HelperPlace: Identifiable, Equatable { var id: String }

/// The open chat: its messages, and what is being typed. `chat` is nil until the first message is sent.
@MainActor
@Observable
final class ChatModel: Identifiable {
    nonisolated let id = UUID()
    @ObservationIgnored private let app: AppModel
    var chat: Chat?
    /// Where a new chat works. nil is the home folder.
    var folder: String?

    private(set) var rows: [Row] = []
    private(set) var isRunning = false
    private(set) var isWaiting = false
    private(set) var hasEarlier = false
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var permissions: [Permission] = []
    private(set) var forms: [AskForm] = []
    /// Goes up when a message is sent, so the page can scroll down.
    private(set) var sent = 0

    private(set) var helpers: [Chat] = []
    private(set) var run: PersistRun?
    /// The helpers' page is open, at this helper or at the list ("").
    var helperPage: HelperPlace?
    private var agentChoice: String?

    /// The list of models is open.
    var isPicking = false
    var draft = ""
    var uploads: [Upload] = []
    /// Picked here, and told to the server with the next message.
    private var choice: ModelRef?

    @ObservationIgnored private var timeline = Timeline()
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var telling: Task<Void, Never>?

    init(app: AppModel, chat: Chat?) {
        self.app = app
        self.chat = chat
        isLoading = chat != nil
    }

    var directory: String? { chat?.directory ?? folder }
    var model: ModelRef? { choice ?? chat?.model ?? app.favorite }
    var agent: String? { agentChoice ?? chat?.agent }
    var workingHelpers: [Chat] { helpers.filter { app.running.contains($0.id) } }
    var isBusy: Bool { isRunning || isWaiting }
    var isEmpty: Bool { chat == nil && rows.isEmpty }

    /// The server hears about it at once, so a /persist run that waits for another model goes on.
    func pick(_ ref: ModelRef) {
        choice = ref
        app.picked(ref)
        guard let id = chat?.id, !isRunning else { return }
        telling?.cancel()
        telling = Task {
            // Model and thinking level are often picked right after each other.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, choice == ref, let api = app.api, (try? await api.choose(id, model: ref)) != nil, choice == ref else { return }
            chat?.model = ref
            choice = nil
        }
    }

    func pick(agent: String) {
        agentChoice = agent
        guard let id = chat?.id else { return }
        app.attempt { api in
            try await api.choose(id, agent: agent)
            self.chat?.agent = agent
            if self.agentChoice == agent { self.agentChoice = nil }
        }
    }

    private func show() {
        let new = timeline.rows
        if new != rows { rows = new }
        if isRunning != timeline.running { isRunning = timeline.running }
        if isWaiting == timeline.waiting.isEmpty { isWaiting = !timeline.waiting.isEmpty }
        if hasEarlier != (timeline.earlier != nil) { hasEarlier = timeline.earlier != nil }
    }

    // MARK: Reading

    func running(_ all: Set<String>) {
        guard let chat else { return }
        timeline.running = all.contains(chat.id)
        show()
    }

    func take(_ event: LiveEvent) {
        if event.type.hasPrefix("permission.") || event.type.hasPrefix("form.") { return loadQuestions() }
        if !timeline.apply(event) { reload(after: .milliseconds(250)) }
        show()
    }

    /// Reads the newest messages again. Several wishes shortly after each other become one.
    func reload(after delay: Duration = .zero) {
        guard let id = chat?.id else { return }
        loading?.cancel()
        loading = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let api = app.api else { return }
            do {
                async let page = api.messages(id)
                async let inbox = api.waiting(id)
                let (messages, waiting) = try await (page, inbox)
                guard !Task.isCancelled else { return }
                timeline.load(messages.items, next: messages.next, waiting: waiting)
                problem = nil
                isLoading = false
                show()
            } catch is CancellationError {
            } catch {
                // A chat that is already on screen stays there. The line on top says that there is no connection.
                guard !Task.isCancelled else { return }
                isLoading = false
                if rows.isEmpty { problem = error.localizedDescription }
            }
        }
        loadQuestions()
        loadHelpers()
    }

    func loadHelpers() {
        guard let id = chat?.id, chat?.isHelper == false else { return }
        Task { if let found = try? await app.api?.helpers(of: id) { helpers = found } }
    }

    /// Once. The bar asks again every few seconds while it shows.
    func loadRun() async {
        guard let id = chat?.id, let home = app.home, let api = app.api else { return }
        do {
            let new = try await api.persist(id, home: home)
            if new != run { run = new }
        } catch {}
    }

    /// "pause", "resume", "stop" or "extend 1h"
    func persist(_ word: String) {
        guard let id = chat?.id else { return }
        app.attempt { api in
            try await api.command(id, name: "persist", text: word, files: [])
            try? await Task.sleep(for: .milliseconds(500))
            await self.loadRun()
        }
    }

    func loadEarlier() async {
        guard let id = chat?.id, let cursor = timeline.earlier, let page = try? await app.api?.messages(id, cursor: cursor), timeline.earlier == cursor else { return }
        timeline.prepend(page.items, next: page.next)
        show()
    }

    private func loadQuestions() {
        guard let id = chat?.id else { return }
        asking?.cancel()
        asking = Task {
            guard let api = app.api else { return }
            async let first = api.permissions(id)
            async let second = api.forms(id)
            let (asked, open) = (try? await first, try? await second)
            guard !Task.isCancelled else { return }
            if let asked { permissions = asked }
            if let open { forms = open }
        }
    }

    // MARK: Sending

    var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !uploads.isEmpty }

    /// "/persist 2h fix it" when there is a command with that name.
    static func command(in text: String, of commands: [Command]) -> (name: String, text: String)? {
        guard text.hasPrefix("/") else { return nil }
        let name = text.dropFirst().prefix { !$0.isWhitespace }
        guard commands.contains(where: { $0.name == name }) else { return nil }
        return (String(name), text.dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines), files = uploads
        draft = ""
        uploads = []
        let id = MessageID.make()
        let shown = files.map { Attachment(uri: $0.uri, mime: $0.mime, name: $0.name) }
        timeline.sent(Message(id: id, created: Date.now.timeIntervalSince1970 * 1000, kind: .user(text: text, files: shown)))
        sent += 1
        show()
        Task {
            do {
                try await deliver(id, text, files)
            } catch {
                timeline.unsend(id)
                draft = draft.isEmpty ? text : text + "\n" + draft
                uploads = files + uploads
                show()
                app.problem = "Not sent. " + error.localizedDescription
            }
        }
    }

    /// Asks the last question once more. The first answer stays, and so do its changes to files.
    func again() {
        guard !isBusy, let id = chat?.id, case let .user(_, text, files, _)? = rows.last(where: { if case .user = $0 { true } else { false } }) else { return }
        let message = MessageID.make()
        timeline.sent(Message(id: message, created: Date.now.timeIntervalSince1970 * 1000, kind: .user(text: text, files: files)))
        sent += 1
        show()
        Task {
            do {
                guard let api = app.api else { throw APIError.offline }
                if let choice, choice != chat?.model { try await api.choose(id, model: choice) }
                try await api.prompt(id, message: message, text: text, files: files.map { ["uri": .string($0.uri), "name": .string($0.name ?? "file")] })
            } catch {
                timeline.unsend(message)
                show()
                app.problem = "Not sent. " + error.localizedDescription
            }
        }
    }

    private func deliver(_ id: String, _ text: String, _ files: [Upload]) async throws {
        guard let api = app.api else { throw APIError.offline }
        let model = self.model
        if chat == nil {
            let new = try await api.create(directory: folder, model: model, agent: agentChoice)
            chat = new
            app.put(new)
            choice = nil
            agentChoice = nil
        } else if let choice, let chat, choice != chat.model {
            try await api.choose(chat.id, model: choice)
            self.chat?.model = choice
            self.choice = nil
        }
        guard let chat else { return }
        if let command = Self.command(in: text, of: app.commands) {
            try await api.command(chat.id, name: command.name, text: command.text, files: files)
            // The server makes its own message out of it.
            timeline.unsend(id)
            show()
            return
        }
        do {
            try await api.prompt(chat.id, message: id, text: text, files: files.map(\.json))
        } catch APIError.offline {
            // Maybe only the answer got lost. The same ID is never counted twice.
            try await Task.sleep(for: .seconds(2))
            try await (app.api ?? api).prompt(chat.id, message: id, text: text, files: files.map(\.json))
        }
    }

    func stop() {
        guard let id = chat?.id else { return }
        app.attempt { try await $0.stop(id) }
    }

    func summarize() {
        guard let id = chat?.id else { return }
        app.attempt { try await $0.summarize(id) }
    }

    // MARK: Answering

    func answer(_ permission: Permission, _ decision: Permission.Decision) {
        app.attempt {
            try await $0.answer(permission, decision)
            self.permissions.removeAll { $0.id == permission.id }
        }
    }

    func answer(_ form: AskForm, _ values: [String: JSON]) {
        app.attempt {
            try await $0.answer(form, form.reply(values))
            self.forms.removeAll { $0.id == form.id }
        }
    }

    func dismiss(_ form: AskForm) {
        app.attempt {
            try await $0.dismiss(form)
            self.forms.removeAll { $0.id == form.id }
        }
    }
}
