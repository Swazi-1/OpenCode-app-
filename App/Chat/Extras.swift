import Foundation

/// A way of working: Build changes files, Plan only thinks.
struct Agent: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var about: String?

    /// Only those a person can pick.
    init?(json: JSON) {
        guard let id = json["id"].text, json["hidden"].bool != true, ["primary", "all"].contains(json["mode"].string ?? "") else { return nil }
        self.id = id
        name = (json["name"].text ?? id).capitalizedFirst
        about = json["description"].text
    }
}

/// A /persist run, as the plugin on the server writes it down.
struct PersistRun: Equatable, Sendable {
    struct Item: Equatable, Sendable { enum Mark: Sendable { case done, stuck, open }; var mark: Mark; var text: String }
    var status: String
    var deadline: Date
    var pausedAt: Date?
    var round: Int
    var done: Int
    var total: Int
    var now: String
    var why: String
    var items: [Item]

    init?(json: JSON) {
        guard let status = json["status"].text, let deadline = json["deadline"].double else { return nil }
        self.status = status
        self.deadline = Date(timeIntervalSince1970: deadline / 1000)
        pausedAt = json["pausedAt"].double.map { Date(timeIntervalSince1970: $0 / 1000) }
        round = json["round"].int ?? 1
        done = json["done"].int ?? 0
        total = json["total"].int ?? 0
        now = Self.plain(json["now"].string ?? "")
        why = json["why"].string ?? ""
        items = json["items"].array.compactMap { item -> Item? in
            guard let text = item.array.last?.string else { return nil }
            let mark: Item.Mark = switch item.array.first?.string { case "x": .done; case "!": .stuck; default: .open }
            return Item(mark: mark, text: Self.plain(text))
        }
    }

    var isPaused: Bool { status == "paused" }
    var isLive: Bool { ["active", "wrapping", "resting"].contains(status) }

    var doing: String {
        switch status {
        case "paused": "Paused" + (why.isEmpty ? "" : ": " + why)
        case "resting": "Waiting" + (why.isEmpty ? "" : ": " + why)
        case "wrapping": "Writing the report"
        default: now.isEmpty ? (total > 0 ? "Improving the result" : "Making a plan") : now
        }
    }

    /// "2h 26m". A paused run doesn't lose time.
    func left(at date: Date = .now) -> String {
        let from = isPaused ? pausedAt ?? date : date
        let minutes = max(0, Int((deadline.timeIntervalSince(from) / 60).rounded()))
        if minutes < 1 { return "under 1m" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*\d+[.)]\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

/// How full a chat is, and with what.
struct ContextUse: Equatable, Sendable {
    struct Share: Identifiable, Equatable, Sendable { var id: String; var name: String; var tokens: Int }
    var used: Int
    var limit: Int
    var shares: [Share]
    var part: Double { limit > 0 ? min(1, Double(used) / Double(limit)) : 0 }

    init?(json: JSON) {
        let window = json["window"]
        guard let limit = window["limit"].int else { return nil }
        self.limit = limit
        let measured = window["measured"].int ?? 0
        used = measured > 0 ? measured : json["estimatedTotal"].int ?? 0
        shares = json["buckets"].array.compactMap { bucket -> Share? in
            guard let id = bucket["id"].text, let tokens = bucket["tokens"].int, tokens > 0 else { return nil }
            return Share(id: id, name: Self.names[id] ?? id.replacingOccurrences(of: "_", with: " ").capitalizedFirst, tokens: tokens)
        }.sorted { $0.tokens > $1.tokens }
    }

    private static let names = [
        "chat": "Messages", "files": "Files", "shell": "Commands", "agents": "Helpers", "media": "Pictures", "compaction": "Summary",
        "notices": "Notes", "skills": "Skills", "agents_global": "Your instructions", "agents_local": "Project instructions", "mcp": "MCP tools",
        "baseline": "OpenCode's own instructions", "reasoning": "Thinking", "codemode": "Code tools", "cm_catalog": "Tool list",
    ]
}

/// The limits of the OpenCode Go plan.
struct PlanLimits: Equatable, Sendable {
    struct Meter: Identifiable, Equatable, Sendable { var name: String; var percent: Double; var resets: Date?; var isLimited: Bool; var id: String { name } }
    var meters: [Meter]

    init?(json: JSON) {
        let go = json["go"]
        meters = [("5 hours", "rolling"), ("This week", "weekly"), ("This month", "monthly")].compactMap { (name, key) -> Meter? in
            guard let percent = go[key]["percent"].double else { return nil }
            return Meter(name: name, percent: percent, resets: go[key]["resetsAt"].double.map { Date(timeIntervalSince1970: $0 / 1000) }, isLimited: go[key]["limited"].bool ?? false)
        }
        if meters.isEmpty { return nil }
    }
}

extension Int {
    /// 950, 12.4k, 1.2M
    var short: String {
        switch self {
        case ..<1000: "\(self)"
        case ..<1_000_000: (Double(self) / 1000).formatted(.number.precision(.fractionLength(0...1))) + "k"
        default: (Double(self) / 1_000_000).formatted(.number.precision(.fractionLength(0...1))) + "M"
        }
    }
}
