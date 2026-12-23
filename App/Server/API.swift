import Foundation

enum APIError: LocalizedError, Equatable {
    /// No answer at all: the connection is gone.
    case offline
    case refused
    case server(status: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .offline: "No connection to your server."
        case .refused: "The server no longer accepts the saved password."
        case let .server(_, message?): message
        case let .server(status, nil): "The server answered with an error (\(status))."
        }
    }
}

/// Everything the app asks of the OpenCode server. Only plain data goes back and forth.
struct API: Sendable {
    let base: URL
    let login: Login
    /// This phone's key for the encrypted outside address.
    let key: String?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    private func request(_ method: String, _ path: String, query: [(String, String)] = [], body: JSON? = nil) -> URLRequest {
        var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            // Also encodes "+" and "&", which URLQueryItem leaves as they are.
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
            parts.percentEncodedQuery = query.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&")
        }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.setValue(login.header, forHTTPHeaderField: "Authorization")
        if let key, base.scheme == "https" { request.setValue(key, forHTTPHeaderField: Connection.deviceHeader) }
        // Pictures come as references and are only fetched when they are shown.
        request.setValue("experimental-media-uri", forHTTPHeaderField: "X-OpenCode-Capabilities")
        if let body {
            request.httpBody = body.data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private static func check(_ response: URLResponse, _ body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.offline }
        switch http.statusCode {
        case 200..<300: return
        case 401: throw APIError.refused
        case 502, 503, 504: throw APIError.offline
        default:
            let answer = try? JSON(data: body)
            throw APIError.server(status: http.statusCode, message: answer?["message"].text ?? answer?["data"]["message"].text ?? answer?["error"].text)
        }
    }

    private func bytes(_ request: URLRequest) async throws -> Data {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw APIError.offline
        }
        try Self.check(response, data)
        return data
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [(String, String)] = [], body: JSON? = nil) async throws -> JSON {
        let data = try await bytes(request(method, path, query: query, body: body))
        guard !data.isEmpty else { return .null }
        guard let answer = try? JSON(data: data) else { throw APIError.server(status: 200, message: "The server's answer could not be read.") }
        return answer
    }

    func get(_ path: String, query: [(String, String)] = []) async throws -> JSON { try await send("GET", path, query: query) }

    private func place(_ directory: String?) -> [(String, String)] { directory.map { [("location[directory]", $0)] } ?? [] }

    // MARK: Chats

    struct Page<Item: Sendable>: Sendable { var items: [Item]; var next: String? }

    /// Newest first, from every folder, without the helpers' own chats.
    func chats(search: String = "", cursor: String? = nil) async throws -> Page<Chat> {
        var query: [(String, String)] = [("limit", "50")]
        if let cursor {
            query.append(("cursor", cursor))
        } else {
            query += [("order", "desc"), ("parentID", "null"), ("archived", "false")]
            if !search.isEmpty { query.append(("search", search)) }
        }
        let answer = try await get("api/session", query: query)
        return Page(items: answer["data"].array.compactMap(Chat.init(json:)), next: answer["cursor"]["next"].text)
    }

    func chat(_ id: String) async throws -> Chat? { Chat(json: try await get("api/session/\(id)")["data"]) }

    func running() async throws -> Set<String> { Set(try await get("api/session/active")["data"].object.keys) }

    /// The helpers a chat has started.
    func helpers(of id: String) async throws -> [Chat] {
        try await get("api/session", query: [("limit", "50"), ("order", "desc"), ("parentID", id)])["data"].array.compactMap(Chat.init(json:))
    }

    func create(directory: String?, model: ModelRef?, agent: String?) async throws -> Chat {
        var body: [String: JSON] = [:]
        if let directory { body["location"] = ["directory": .string(directory)] }
        if let model { body["model"] = model.json }
        if let agent { body["agent"] = .string(agent) }
        guard let chat = Chat(json: try await send("POST", "api/session", body: .object(body))["data"]) else {
            throw APIError.server(status: 200, message: "The server did not make a chat.")
        }
        return chat
    }

    func rename(_ id: String, _ title: String) async throws { try await send("PATCH", "api/session/\(id)", body: ["title": .string(title)]) }
    func archive(_ id: String) async throws { try await send("PATCH", "api/session/\(id)", body: ["archived": true]) }
    func delete(_ id: String) async throws { try await send("DELETE", "api/session/\(id)") }
    func viewed(_ id: String, idle: Double) async throws { try await send("POST", "api/session/\(id)/view", body: ["idle": .number(idle)]) }

    // MARK: Messages

    /// The newest messages, oldest first. `next` leads to earlier ones.
    func messages(_ id: String, cursor: String? = nil) async throws -> Page<Message> {
        let limit = 60
        let query = cursor.map { [("limit", "\(limit)"), ("cursor", $0)] } ?? [("limit", "\(limit)"), ("order", "desc")]
        let answer = try await get("api/session/\(id)/message", query: query)
        let raw = answer["data"].array
        return Page(items: raw.reversed().compactMap(Message.init(json:)), next: raw.count == limit ? answer["cursor"]["next"].text : nil)
    }

    /// Messages the AI hasn't picked up yet.
    func waiting(_ id: String) async throws -> [Message] {
        try await get("api/session/\(id)/inbox")["data"].array.compactMap { Message(inbox: $0, id: $0["id"].text) }
    }

    /// The same message ID twice counts once, so trying again after a lost answer is safe.
    func prompt(_ id: String, message: String, text: String, files: [JSON]) async throws {
        var body: [String: JSON] = ["id": .string(message), "text": .string(text)]
        if !files.isEmpty { body["files"] = .array(files) }
        try await send("POST", "api/session/\(id)/prompt", body: .object(body))
    }

    func command(_ id: String, name: String, text: String, files: [Upload]) async throws {
        var body: [String: JSON] = ["name": .string(name), "text": .string(text)]
        if !files.isEmpty { body["files"] = .array(files.map(\.json)) }
        try await send("POST", "api/session/\(id)/command", body: .object(body))
    }

    func choose(_ id: String, model: ModelRef) async throws { try await send("POST", "api/session/\(id)/model", body: ["model": model.json]) }
    func choose(_ id: String, agent: String) async throws { try await send("POST", "api/session/\(id)/agent", body: ["agent": .string(agent)]) }
    func stop(_ id: String) async throws { try await send("POST", "api/session/\(id)/interrupt") }
    func summarize(_ id: String) async throws { try await send("POST", "api/session/\(id)/compact", body: .object([:])) }

    func picture(_ uri: String) async throws -> Data {
        if uri.hasPrefix("data:") {
            guard let comma = uri.firstIndex(of: ","), let data = Data(base64Encoded: String(uri[uri.index(after: comma)...])) else {
                throw APIError.server(status: 200, message: "The picture could not be read.")
            }
            return data
        }
        guard uri.hasPrefix("media:") else { throw APIError.server(status: 404, message: "The picture could not be found.") }
        return try await bytes(request("GET", "api/experimental/media/\(uri.dropFirst(6))"))
    }

    // MARK: Looking closer

    /// What changed in the files: by the last answer, or since the chat began.
    func changes(_ id: String, all: Bool) async throws -> [FileChange] {
        var query: [(String, String)] = [("context", "3")]
        if all {
            let path = "api/session/\(id)/message"
            async let first = get(path, query: [("limit", "1"), ("order", "asc"), ("type", "user")])
            async let last = get(path, query: [("limit", "1"), ("order", "desc"), ("type", "user")])
            let ends = try await (first["data"].array.first?["id"].text, last["data"].array.first?["id"].text)
            guard let from = ends.0, let to = ends.1 else { return [] }
            query += [("from", from), ("to", to)]
        }
        return try await get("api/session/\(id)/diff", query: query)["data"].array.compactMap(FileChange.init(json:))
    }

    func context(_ id: String) async throws -> ContextUse? {
        ContextUse(json: try await get("api/experimental/session/\(id)/context/usage", query: [("topItems", "1"), ("includeText", "false")])["data"])
    }

    func limits(_ directory: String?) async throws -> PlanLimits? { PlanLimits(json: try await get("api/experimental/usage/limits", query: place(directory))["data"]) }

    /// nil when no /persist run ever was in this chat.
    func persist(_ id: String, home: String) async throws -> PersistRun? {
        do {
            return PersistRun(json: try await get("api/fs/read/.local/share/opencode-persist/view/\(id).json", query: place(home)))
        } catch APIError.server(status: 404, message: _) {
            return nil
        }
    }

    // MARK: Questions

    func permissions(_ id: String) async throws -> [Permission] { try await get("api/session/\(id)/permission")["data"].array.compactMap(Permission.init(json:)) }
    func forms(_ id: String) async throws -> [AskForm] { try await get("api/session/\(id)/form")["data"].array.compactMap(AskForm.init(json:)) }
    func answer(_ permission: Permission, _ decision: Permission.Decision) async throws {
        try await send("POST", "api/session/\(permission.chat)/permission/\(permission.id)/reply", body: ["decision": .string(decision.rawValue)])
    }
    func answer(_ form: AskForm, _ values: [String: JSON]) async throws {
        try await send("POST", "api/session/\(form.chat)/form/\(form.id)/reply", body: ["answer": .object(values)])
    }
    func dismiss(_ form: AskForm) async throws { try await send("DELETE", "api/session/\(form.chat)/form/\(form.id)") }

    // MARK: What there is to choose from

    func models(_ directory: String?) async throws -> [AIModel] {
        async let list = get("api/model", query: place(directory))
        async let providers = try? get("api/provider", query: place(directory))
        var names: [String: String] = [:]
        for provider in await providers?["data"].array ?? [] { if let id = provider["id"].text { names[id] = provider["name"].text } }
        return try await list["data"].array.compactMap { AIModel(json: $0, providers: names) }
    }

    func defaultModel(_ directory: String?) async throws -> ModelRef? { ModelRef(json: try await get("api/model/default", query: place(directory))["data"]) }

    func agents(_ directory: String?) async throws -> [Agent] { try await get("api/agent", query: place(directory))["data"].array.compactMap(Agent.init(json:)) }

    func commands(_ directory: String?) async throws -> [Command] {
        try await get("api/command", query: place(directory))["data"].array.compactMap(Command.init(json:)).sorted { $0.name < $1.name }
    }

    /// Folders with a project, the most recently used first.
    func projects() async throws -> [Project] {
        try await get("api/project").array.compactMap(Project.init(json:)).sorted { $0.active > $1.active }
    }

    func home() async throws -> String? { try await get("api/location")["directory"].text }

    /// The folders inside a folder, hidden ones left out.
    func folders(in directory: String) async throws -> [String] {
        try await get("api/fs/list", query: place(directory))["data"].array
            .filter { $0["type"].string == "directory" }
            .compactMap { $0["path"].text?.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/").last }
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The server has no call for this, so it runs one harmless command.
    func makeFolder(_ name: String, in directory: String) async throws {
        let path = (directory == "/" ? "" : directory) + "/" + name
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var shell = try await send("POST", "api/shell", query: place(directory), body: ["command": .string("mkdir -- " + quoted), "timeout": .number(10_000)])["data"]
        guard let id = shell["id"].text else { throw APIError.server(status: 200, message: "The folder could not be made.") }
        for _ in 0..<60 where shell["status"].string == "running" {
            try await Task.sleep(for: .milliseconds(100))
            shell = try await get("api/shell/\(id)", query: place(directory))["data"]
        }
        guard shell["exit"].int == 0 else { throw APIError.server(status: 200, message: "The folder could not be made here.") }
    }

    // MARK: Live

    /// What happens on the server while it happens. Ends with an error when the connection is lost.
    func live() -> AsyncThrowingStream<LiveEvent, any Error> {
        AsyncThrowingStream { out in
            let job = Task.detached {
                do {
                    var lines = try await open(types: LiveEvent.types)
                    // A server that doesn't know one of the names refuses the list. Then everything comes.
                    if lines == nil { lines = try await open(types: []) }
                    guard let lines else { throw APIError.offline }
                    for try await line in lines.lines where line.hasPrefix("data:") {
                        if let json = try? JSON(data: Data(line.dropFirst(5).utf8)), let event = LiveEvent(json: json) { out.yield(event) }
                    }
                    out.finish(throwing: APIError.offline)
                } catch {
                    out.finish(throwing: error is APIError || error is CancellationError ? error : APIError.offline as any Error)
                }
            }
            out.onTermination = { _ in job.cancel() }
        }
    }

    private func open(types: [String]) async throws -> URLSession.AsyncBytes? {
        var request = self.request("GET", "api/event", query: types.map { ("types", $0) })
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // The server says something every 15 seconds, so silence means the connection is gone.
        request.timeoutInterval = 40
        let (lines, response) = try await Self.session.bytes(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 400, !types.isEmpty { return nil }
        try Self.check(response, Data())
        return lines
    }
}

struct LiveEvent: Equatable, Sendable {
    var type: String
    var created: Double
    var data: JSON
    var chat: String? { data["sessionID"].text ?? data["form"]["sessionID"].text }

    init(type: String, created: Double = 0, data: JSON) {
        self.type = type
        self.created = created
        self.data = data
    }

    init?(json: JSON) {
        guard let type = json["type"].text else { return nil }
        self.init(type: type, created: json["created"].double ?? Date().timeIntervalSince1970 * 1000, data: json["data"])
    }

    /// Only what the app shows, to save mobile data.
    static let types = [
        "session.created", "session.deleted", "session.renamed", "session.archived", "session.unarchived", "session.viewed",
        "session.model.selected", "session.agent.selected", "session.moved", "session.inbox.enqueued", "session.inbox.delivered", "session.inbox.cancelled",
        "session.execution.started", "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted",
        "session.step.started", "session.step.ended", "session.step.failed", "session.retry.scheduled",
        "session.text.started", "session.text.delta", "session.text.ended",
        "session.reasoning.started", "session.reasoning.delta", "session.reasoning.ended",
        "session.tool.input.started", "session.tool.input.ended", "session.tool.called", "session.tool.progress",
        "session.tool.success", "session.tool.failed", "session.synthetic", "session.skill.activated",
        "session.shell.started", "session.shell.ended",
        "session.compaction.started", "session.compaction.ended", "session.compaction.failed", "session.revert.committed",
        "permission.asked", "permission.replied", "form.created", "form.replied", "form.cancelled",
    ]
}
