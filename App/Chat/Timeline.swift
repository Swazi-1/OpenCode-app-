import Foundation

/// The messages of one chat, kept up to date by what the server reports. No drawing and no network in here.
struct Timeline: Equatable, Sendable {
    private(set) var messages: [Message] = []
    /// Sent, but not picked up by the AI yet.
    private(set) var waiting: [Message] = []
    /// Leads to earlier messages, if there are any.
    private(set) var earlier: String?
    var running = false
    /// Texts whose beginning we saw. A text that was already half written shows up when it is finished.
    private var live: Set<String> = []
    /// Sent from here, and the server hasn't said yet that it has them.
    private var unconfirmed: Set<String> = []

    // MARK: Loading

    /// Takes the newest page. Messages from before it stay, and so does what is further along here.
    mutating func load(_ page: [Message], next: String?, waiting inbox: [Message]) {
        let known = Dictionary(messages.map { ($0.id, $0) }) { $1 }
        let fresh = page.map { message in known[message.id].map { Self.newer(server: message, here: $0) } ?? message }
        let ids = Set(page.map(\.id))
        if let first = page.first, let place = messages.firstIndex(where: { $0.id == first.id }) {
            let old = messages[..<place].filter { !ids.contains($0.id) }
            messages = old + fresh + tail(ids, after: page.last)
        } else {
            messages = fresh + tail(ids, after: page.last)
            earlier = next
        }
        let all = Set(messages.map(\.id))
        let listed = Set(inbox.map(\.id))
        waiting = inbox.filter { !all.contains($0.id) } + waiting.filter { !all.contains($0.id) && !listed.contains($0.id) && unconfirmed.contains($0.id) }
        unconfirmed.subtract(all.union(listed))
        // What is complete now needs no more pieces.
        let complete = Set(messages.filter { if case let .assistant(reply) = $0.kind { reply.completed != nil } else { false } }.map(\.id))
        live = live.filter { !complete.contains(String($0.prefix { $0 != "/" })) }
    }

    /// Messages that began while the page was on its way.
    private func tail(_ ids: Set<String>, after last: Message?) -> [Message] {
        messages.filter { !ids.contains($0.id) && $0.created > (last?.created ?? 0) }
    }

    mutating func prepend(_ page: [Message], next: String?) {
        let ids = Set(messages.map(\.id))
        messages = page.filter { !ids.contains($0.id) } + messages
        earlier = next
    }

    private static func newer(server: Message, here: Message) -> Message {
        guard case let .assistant(theirs) = server.kind, case let .assistant(ours) = here.kind else { return server }
        if ours.completed != nil, theirs.completed == nil { return here }
        guard theirs.completed == nil else { return server }
        // The server keeps a text only once it is finished. Until then ours has more.
        var merged = theirs
        for (place, part) in ours.parts.enumerated() {
            guard place < merged.parts.count else {
                merged.parts.append(part)
                continue
            }
            switch (merged.parts[place], part) {
            case let (.text(a), .text(b)) where b.count > a.count: merged.parts[place] = part
            case let (.thinking(a, _), .thinking(b, _)) where b.count > a.count: merged.parts[place] = part
            case let (.tool(a), .tool(b)) where a.id == b.id && b.status.rawValue > a.status.rawValue: merged.parts[place] = part
            default: break
            }
        }
        var message = server
        message.kind = .assistant(merged)
        return message
    }

    // MARK: Sending

    mutating func sent(_ message: Message) {
        guard !knows(message.id) else { return }
        waiting.append(message)
        unconfirmed.insert(message.id)
    }

    mutating func unsend(_ id: String) {
        waiting.removeAll { $0.id == id }
        unconfirmed.remove(id)
    }

    func knows(_ id: String) -> Bool { waiting.contains { $0.id == id } || messages.contains { $0.id == id } }

    // MARK: Live

    /// Returns false when the chat must be read again to be right.
    mutating func apply(_ event: LiveEvent) -> Bool {
        let data = event.data
        switch event.type {
        case "session.inbox.enqueued":
            if let message = Message(inbox: data["item"], id: data["inboxID"].text, created: event.created) {
                sent(message)
                unconfirmed.remove(message.id)
            }
        case "session.inbox.delivered":
            guard let place = waiting.firstIndex(where: { $0.id == data["inboxID"].text }) else { return knows(data["inboxID"].string ?? "") }
            var message = waiting.remove(at: place)
            unconfirmed.remove(message.id)
            message.created = event.created
            messages.append(message)
        case "session.inbox.cancelled":
            unsend(data["inboxID"].string ?? "")

        case "session.execution.started": running = true
        case "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted":
            running = false
            live = []
            // Reading it again puts every end mark and result in place.
            return false

        case "session.step.started":
            guard let id = data["assistantMessageID"].text else { break }
            running = true
            if let place = self.place(id) {
                if case let .assistant(reply) = messages[place].kind, reply.completed == nil {
                    edit(id) { $0.retry = nil; $0.error = nil }
                }
            } else {
                messages.append(Message(id: id, created: data["started"].double ?? event.created, kind: .assistant(Reply(model: ModelRef(json: data["model"])))))
            }
        case "session.step.ended": edit(data) { $0.completed = event.created; $0.retry = nil }
        case "session.step.failed":
            edit(data) {
                $0.completed = event.created
                $0.retry = nil
                $0.error = Problem(json: data["error"]) ?? Problem(text: "Something went wrong.")
            }
        case "session.retry.scheduled": edit(data) { $0.retry = data["error"]["message"].text ?? "Trying again" }

        case "session.text.started", "session.reasoning.started":
            let thinking = event.type.hasPrefix("session.reasoning")
            guard let reply = self.reply(data) else { return false }
            let count = places(in: reply, thinking: thinking).count
            let ordinal = data["ordinal"].int ?? count
            if ordinal < count { break }
            guard ordinal == count else { return false }
            live.insert(key(data, thinking))
            edit(data) { $0.parts.append(thinking ? .thinking("", done: false) : .text("")) }
        case "session.text.delta", "session.reasoning.delta":
            let thinking = event.type.hasPrefix("session.reasoning")
            guard live.contains(key(data, thinking)) else { break }
            write(data, thinking) { $0 + (data["delta"].string ?? "") }
        case "session.text.ended", "session.reasoning.ended":
            let thinking = event.type.hasPrefix("session.reasoning")
            live.remove(key(data, thinking))
            return write(data, thinking, done: true) { _ in data["text"].string ?? "" }

        case "session.tool.input.started":
            guard let id = data["id"].text else { break }
            guard let reply = self.reply(data) else { return false }
            if reply.parts.contains(where: { if case let .tool(call) = $0 { call.id == id } else { false } }) { break }
            edit(data) { $0.parts.append(.tool(ToolCall(id: id, name: data["name"].text ?? "tool"))) }
        case "session.tool.called":
            return tool(data) {
                $0.input = data["input"]
                if $0.status == .writing { $0.status = .running }
            }
        case "session.tool.progress": return tool(data) { $0.take(content: .null, metadata: data["metadata"]) }
        case "session.tool.success":
            return tool(data) {
                $0.status = .done
                $0.take(content: data["content"], metadata: data["metadata"])
            }
        case "session.tool.failed":
            return tool(data) {
                $0.status = .failed
                $0.take(content: data["content"], metadata: data["metadata"])
                $0.error = data["error"]["message"].text ?? "Failed"
            }

        case "session.synthetic", "session.skill.activated", "session.shell.started", "session.shell.ended",
             "session.compaction.started", "session.compaction.ended", "session.compaction.failed":
            return false
        default: break
        }
        return true
    }

    // MARK: Finding and changing

    private func key(_ data: JSON, _ thinking: Bool) -> String { "\(data["assistantMessageID"].string ?? "")/\(thinking)/\(data["ordinal"].int ?? 0)" }

    // Nearly always one of the last.
    private func place(_ id: String) -> Int? { messages.lastIndex { $0.id == id } }

    private func reply(_ data: JSON) -> Reply? {
        guard let id = data["assistantMessageID"].text, let place = self.place(id), case let .assistant(reply) = messages[place].kind else { return nil }
        return reply
    }

    private mutating func edit(_ data: JSON, _ change: (inout Reply) -> Void) { edit(data["assistantMessageID"].string ?? "", change) }

    private mutating func edit(_ id: String, _ change: (inout Reply) -> Void) {
        guard let place = self.place(id), case var .assistant(reply) = messages[place].kind else { return }
        change(&reply)
        messages[place].kind = .assistant(reply)
    }

    private func places(in reply: Reply, thinking: Bool) -> [Int] {
        reply.parts.indices.filter {
            switch reply.parts[$0] {
            case .text: !thinking
            case .thinking: thinking
            case .tool: false
            }
        }
    }

    /// Texts are numbered within their own kind.
    @discardableResult
    private mutating func write(_ data: JSON, _ thinking: Bool, done: Bool = false, _ change: (String) -> String) -> Bool {
        guard let reply = self.reply(data) else { return false }
        let all = places(in: reply, thinking: thinking)
        guard let ordinal = data["ordinal"].int, all.indices.contains(ordinal) else { return false }
        let text = change(reply.parts[all[ordinal]].words ?? "")
        edit(data) { $0.parts[all[ordinal]] = thinking ? .thinking(text, done: done) : .text(text) }
        return true
    }

    private mutating func tool(_ data: JSON, _ change: (inout ToolCall) -> Void) -> Bool {
        guard let id = data["id"].text, let reply = self.reply(data) else { return false }
        for (place, part) in reply.parts.enumerated() {
            guard case var .tool(call) = part, call.id == id else { continue }
            change(&call)
            edit(data) { $0.parts[place] = .tool(call) }
            return true
        }
        return false
    }
}

/// What the chat page shows, top to bottom.
enum Row: Identifiable, Equatable {
    case user(id: String, text: String, files: [Attachment], waiting: Bool)
    case text(id: String, String, typing: Bool)
    case work(id: String, [Step], busy: Bool)
    case note(id: String, String, symbol: String)
    case failure(id: String, Problem)
    /// The end of a whole answer: copy it, and which model wrote it.
    case end(id: String, answer: String, model: ModelRef?)

    enum Step: Equatable, Identifiable {
        case thinking(id: String, String, done: Bool)
        case tool(ToolCall)
        var pictures: [Attachment] { if case let .tool(call) = self { call.pictures } else { [] } }
        var id: String {
            switch self {
            case let .thinking(id, _, _): id
            case let .tool(call): call.id
            }
        }
    }

    var id: String {
        switch self {
        case let .user(id, _, _, _), let .text(id, _, _), let .work(id, _, _), let .note(id, _, _), let .failure(id, _), let .end(id, _, _): id
        }
    }
}

extension Timeline {
    /// Steps between two texts become one line that can be opened.
    var rows: [Row] {
        var rows: [Row] = []
        var steps: [Row.Step] = []
        var answer: [String] = []
        var last: (id: String, model: ModelRef?)?

        func closeSteps(busy: Bool) {
            guard let first = steps.first else { return }
            rows.append(.work(id: "work-" + first.id, steps, busy: busy))
            steps = []
        }
        func closeAnswer() {
            closeSteps(busy: false)
            if let last, !answer.isEmpty { rows.append(.end(id: "end-" + last.id, answer: answer.joined(separator: "\n\n"), model: last.model)) }
            answer = []
            last = nil
        }

        for message in messages {
            switch message.kind {
            case .hidden: continue
            case let .user(text, files):
                closeAnswer()
                rows.append(.user(id: message.id, text: text, files: files, waiting: false))
            case let .note(text, symbol):
                closeSteps(busy: false)
                rows.append(.note(id: message.id, text, symbol: symbol))
            case let .failure(problem):
                closeSteps(busy: false)
                // The step already showed the same error.
                if case let .failure(_, before)? = rows.last, before == problem { continue }
                rows.append(.failure(id: message.id, problem))
            case let .assistant(reply):
                last = (message.id, reply.model)
                for (place, part) in reply.parts.enumerated() {
                    let id = "\(message.id)-\(place)"
                    switch part {
                    case let .text(text):
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                        closeSteps(busy: false)
                        answer.append(text)
                        rows.append(.text(id: id, text, typing: reply.completed == nil && place == reply.parts.count - 1))
                    case let .thinking(text, done):
                        // Some models hide their thoughts.
                        if text.isEmpty && done { continue }
                        steps.append(.thinking(id: id, text, done: done || reply.completed != nil))
                    case let .tool(call): steps.append(.tool(call))
                    }
                }
                if let error = reply.error {
                    closeSteps(busy: false)
                    rows.append(.failure(id: message.id + "-error", error))
                } else if let retry = reply.retry {
                    closeSteps(busy: false)
                    rows.append(.note(id: message.id + "-retry", "Trying again: \(retry)", symbol: "arrow.clockwise"))
                }
            }
        }
        if running { closeSteps(busy: true) } else { closeAnswer() }
        for message in waiting {
            if case let .user(text, files) = message.kind { rows.append(.user(id: message.id, text: text, files: files, waiting: true)) }
        }
        return rows
    }
}

extension [Row] {
    /// Splits off the last question with everything after it. That part starts at the top of the page, like
    /// in the Claude app. `limit` keeps very long answers out of it, since that part is always drawn whole.
    func turn(isRunning: Bool, limit: Int = 30) -> (before: ArraySlice<Row>, turn: ArraySlice<Row>) {
        let start = lastIndex {
            guard case let .user(_, _, _, waiting) = $0 else { return false }
            // A message sent in between waits below the answer that is still being written.
            return !(waiting && isRunning)
        }
        let place = Swift.max(start ?? 0, count - limit)
        return (self[..<place], self[place...])
    }
}
