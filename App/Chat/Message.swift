import Foundation

struct Message: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case user(text: String, files: [Attachment])
        case assistant(Reply)
        /// A small grey line, such as "Chat summarized".
        case note(String, symbol: String)
        case failure(Problem)
        /// Known, but not shown.
        case hidden
    }

    var id: String
    var created: Double
    var kind: Kind

    init(id: String, created: Double, kind: Kind) {
        self.id = id
        self.created = created
        self.kind = kind
    }

    init?(json: JSON) {
        guard let id = json["id"].text else { return nil }
        self.init(id: id, created: json["time"]["created"].double ?? 0, kind: Self.kind(json))
    }

    /// A message that waits for the AI: an item of the inbox, or the event that announces it.
    init?(inbox item: JSON, id: String?, created: Double? = nil) {
        guard let id, item["type"].string == "user" else { return nil }
        self.init(id: id, created: created ?? item["time"]["created"].double ?? 0, kind: Self.user(item["payload"]))
    }

    private static func user(_ json: JSON) -> Kind {
        let extra = json["metadata"]
        let text = extra["displayText"].string ?? json["text"].string ?? ""
        if !extra["notification"].isNull { return .note(text.firstLine(max: 120) ?? "Background task finished", symbol: "bell") }
        return .user(text: text, files: json["files"].array.compactMap(Attachment.init(json:)))
    }

    private static func kind(_ json: JSON) -> Kind {
        switch json["type"].string {
        case "user": return user(json)
        case "assistant": return .assistant(Reply(json: json))
        case "synthetic": return json["description"].text.map { Kind.note($0.firstLine(max: 120) ?? $0, symbol: "info.circle") } ?? .hidden
        case "skill": return .note("Using the skill \(json["name"].text ?? "")", symbol: "sparkles")
        case "shell": return .note("$ " + (json["command"].text?.firstLine(max: 120) ?? ""), symbol: "terminal")
        case "compaction":
            switch json["status"].string {
            case "running": return .note("Summarizing the chat…", symbol: "arrow.down.right.and.arrow.up.left")
            case "failed": return .failure(Problem(text: "The chat could not be summarized. " + (json["error"]["message"].text ?? "")))
            default: return .note("Chat summarized to make room", symbol: "arrow.down.right.and.arrow.up.left")
            }
        case "idle":
            switch json["outcome"].string {
            case "interrupted": return .note("Stopped", symbol: "stop.circle")
            case "failed": return .failure(Problem(json: json["error"]) ?? Problem(text: "The AI stopped with an error."))
            default: return .hidden
            }
        default: return .hidden
        }
    }
}

/// Why the AI could not go on.
struct Problem: Equatable, Sendable {
    var text: String
    /// The model may not be used any more for now. Another one helps.
    var needsModel = false

    init(text: String, needsModel: Bool = false) {
        self.text = text
        self.needsModel = needsModel
    }

    init?(json: JSON) {
        guard let message = json["message"].text else { return nil }
        switch json["type"].string {
        // The server says "OpenCode Go is active", which hides what happened.
        case "provider.go-active":
            self.init(text: "This free model has reached its limit. Pick a model from your OpenCode Go plan, or try again later.", needsModel: true)
        case "provider.free-limit", "provider.go-limit", "provider.go-access", "provider.budget-limit", "provider.model-budget-limit":
            self.init(text: message, needsModel: true)
        default: self.init(text: message)
        }
    }
}

/// One answer of the AI, or one step of a longer one.
struct Reply: Equatable, Sendable {
    var model: ModelRef?
    var parts: [Part] = []
    var error: Problem?
    var retry: String?
    var completed: Double?

    init(model: ModelRef?) { self.model = model }

    init(json: JSON) {
        model = ModelRef(json: json["model"])
        parts = json["content"].array.compactMap(Part.init(json:))
        error = Problem(json: json["error"])
        retry = json["retry"]["error"]["message"].text
        completed = json["time"]["completed"].double
    }
}

enum Part: Equatable, Sendable {
    case text(String)
    case thinking(String, done: Bool)
    case tool(ToolCall)

    init?(json: JSON) {
        switch json["type"].string {
        case "text": self = .text(json["text"].string ?? "")
        case "reasoning": self = .thinking(json["text"].string ?? "", done: json["time"]["completed"].double != nil)
        case "tool":
            guard let call = ToolCall(json: json) else { return nil }
            self = .tool(call)
        default: return nil
        }
    }

    var words: String? {
        switch self {
        case let .text(text), let .thinking(text, _): text
        case .tool: nil
        }
    }
}

struct Attachment: Identifiable, Equatable, Hashable, Sendable {
    var uri: String
    var mime: String
    var name: String?
    var id: String { String(uri.prefix(80)) + "\(uri.count)" + (name ?? "") }
    var isPicture: Bool { mime.hasPrefix("image/") }

    init(uri: String, mime: String, name: String?) {
        self.uri = uri
        self.mime = mime
        self.name = name
    }

    init?(json: JSON) {
        guard let mime = json["mime"].text else { return nil }
        name = json["name"].text
        self.mime = mime
        if let uri = json["uri"].text {
            self.uri = uri
        } else if let data = json["data"].text {
            uri = data.hasPrefix("media:") || data.hasPrefix("data:") ? data : "data:\(mime);base64,\(data)"
        } else {
            return nil
        }
    }
}

struct FileChange: Equatable, Identifiable, Sendable {
    var file: String
    var patch: String
    var added: Int
    var removed: Int
    var id: String { file }

    init?(json: JSON) {
        guard let file = json["file"].text else { return nil }
        self.file = file
        patch = json["patch"].string ?? ""
        added = json["additions"].int ?? 0
        removed = json["deletions"].int ?? 0
    }
}

struct ToolCall: Equatable, Identifiable, Sendable {
    enum Status: Int, Sendable { case writing, running, done, failed }
    var id: String
    var name: String
    var status: Status
    var input: JSON = .null
    var output = ""
    var pictures: [Attachment] = []
    var changes: [FileChange] = []
    /// The chat of a helper this call started.
    var helper: String?
    var error: String?

    init(id: String, name: String) {
        self.id = id
        self.name = name
        status = .writing
    }

    init?(json: JSON) {
        guard let id = json["id"].text, let name = json["name"].text else { return nil }
        self.init(id: id, name: name)
        let state = json["state"]
        switch state["status"].string {
        case "completed": status = .done
        case "error": status = .failed
        case "running": status = .running
        default: status = .writing
        }
        if case .object = state["input"] { input = state["input"] }
        take(content: state["content"], metadata: state["metadata"])
        error = state["error"]["message"].text
    }

    mutating func take(content: JSON, metadata: JSON) {
        let content = content.array
        if !content.isEmpty {
            output = content.compactMap { $0["text"].text }.joined(separator: "\n")
            pictures = content.compactMap { $0["type"].string == "file" ? Attachment(json: $0) : nil }.filter(\.isPicture)
        }
        let files = metadata["files"].array.compactMap(FileChange.init(json:))
        if !files.isEmpty { changes = files }
        if let chat = metadata["sessionID"].text { helper = chat }
    }

    private var path: String? { (input["path"].text ?? input["filePath"].text)?.split(separator: "/").last.map(String.init) }

    /// One line about this step.
    var title: String {
        switch name {
        case "shell", "bash": input["description"].text ?? input["command"].text?.firstLine(max: 90) ?? "Command"
        case "edit", "patch", "apply_patch": "Edit " + (path ?? changes.first.map { Project.name(of: $0.file) } ?? "file")
        case "write": "Write " + (path ?? "file")
        case "read": "Read " + (path ?? "file")
        case "grep": "Search for “\(input["pattern"].text ?? "")”"
        case "glob": "Find files “\(input["pattern"].text ?? "")”"
        case "webfetch": "Open " + (input["url"].text.flatMap { URL(string: $0)?.host() } ?? "a web page")
        case "websearch": "Search the web for “\(input["query"].text ?? "")”"
        case "subagent", "task": "Helper: " + (input["description"].text ?? input["agent"].text ?? "")
        case "skill": "Use the skill " + (input["id"].text ?? input["name"].text ?? "")
        case "todowrite": "Update the to-do list"
        case "question": "Ask you a question"
        default: name.replacingOccurrences(of: "_", with: " ").capitalizedFirst
        }
    }

    var symbol: String {
        switch name {
        case "shell", "bash": "terminal"
        case "edit", "patch", "apply_patch", "write": "pencil"
        case "read": "doc.text"
        case "grep", "glob": "magnifyingglass"
        case "webfetch", "websearch": "globe"
        case "subagent", "task": "person.2"
        case "skill": "sparkles"
        case "todowrite": "checklist"
        case "question": "questionmark.bubble"
        default: "wrench.adjustable"
        }
    }

    /// The whole of what the tool was asked to do, for the detail page.
    var request: String? {
        input["command"].text ?? input["content"].text ?? input["code"].text ?? input["prompt"].text ?? input["url"].text ?? input["path"].text ?? input["query"].text
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }

    /// The first line with words, cut when it is long.
    func firstLine(max: Int) -> String? {
        guard let line = split(whereSeparator: \.isNewline).lazy.map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        return line.count > max ? String(line.prefix(max)) + "…" : line
    }
}
