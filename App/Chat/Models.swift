import Foundation

struct ModelRef: Hashable, Codable, Sendable {
    var provider: String
    var id: String
    /// How hard the model thinks, such as "high".
    var effort: String?

    init(provider: String, id: String, effort: String? = nil) {
        self.provider = provider
        self.id = id
        self.effort = effort
    }

    init?(json: JSON) {
        guard let id = json["id"].text, let provider = json["providerID"].text else { return nil }
        self.init(provider: provider, id: id, effort: json["variant"].text.flatMap { $0 == "default" ? nil : $0 })
    }

    var json: JSON {
        var fields: [String: JSON] = ["id": .string(id), "providerID": .string(provider)]
        if let effort { fields["variant"] = .string(effort) }
        return .object(fields)
    }

    func same(as other: ModelRef?) -> Bool { other?.id == id && other?.provider == provider }
}

struct AIModel: Identifiable, Hashable, Codable, Sendable {
    var ref: ModelRef
    var name: String
    var provider: String
    var efforts: [String]
    var seesPictures: Bool
    var free: Bool
    var id: String { ref.provider + "/" + ref.id }

    init?(json: JSON, providers: [String: String]) {
        guard let ref = ModelRef(json: json), json["enabled"].bool != false, json["status"].string != "deprecated" else { return nil }
        self.ref = ModelRef(provider: ref.provider, id: ref.id)
        name = json["name"].text ?? ref.id
        provider = providers[ref.provider] ?? ref.provider
        efforts = json["variants"].array.compactMap { $0["id"].text }.filter { $0 != "default" }
        seesPictures = json["capabilities"]["input"].array.contains { $0.string?.hasPrefix("image") == true }
        let cost = json["cost"].array.first
        free = cost.map { $0["input"].double == 0 && $0["output"].double == 0 } ?? false
    }
}

struct Command: Identifiable, Hashable, Sendable {
    var name: String
    var about: String?
    var id: String { name }

    init?(json: JSON) {
        guard let name = json["name"].text else { return nil }
        self.name = name
        about = json["description"].text
    }
}

struct Project: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var directory: String
    var name: String
    var active: Double

    init?(json: JSON) {
        guard let id = json["id"].text, let directory = json["canonical"].text, directory != "/" else { return nil }
        self.id = id
        self.directory = directory
        name = json["name"].text ?? Self.name(of: directory)
        active = json["time"]["active"].double ?? 0
    }

    static func name(of directory: String) -> String { directory.split(separator: "/").last.map(String.init) ?? directory }
}

struct Chat: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var title: String?
    var directory: String
    var updated: Double
    /// When the AI last finished, and when a person last looked.
    var idle: Double?
    var viewed: Double?
    var model: ModelRef?
    var isHelper: Bool
    var isArchived: Bool
    var parent: String?
    var agent: String?
    var tokens: Int?
    var cost: Double?

    init?(json: JSON) {
        guard let id = json["id"].text else { return nil }
        self.id = id
        title = json["title"].text
        directory = json["location"]["directory"].text ?? ""
        updated = json["time"]["updated"].double ?? json["time"]["created"].double ?? 0
        idle = json["time"]["idle"].double
        viewed = json["time"]["viewed"].double
        model = ModelRef(json: json["model"])
        parent = json["parentID"].text
        isHelper = parent != nil
        agent = json["agent"].text
        let used = json["tokens"]
        tokens = [used["input"], used["output"], used["reasoning"], used["cache"]["read"], used["cache"]["write"]].compactMap(\.int).reduce(0, +)
        cost = json["cost"].double
        isArchived = json["time"]["archived"].double != nil
    }

    var name: String { title ?? "New chat" }
    var isUnread: Bool { idle.map { $0 > (viewed ?? 0) } ?? false }
}

/// The AI asks whether it may do something.
struct Permission: Identifiable, Equatable, Sendable {
    enum Decision: String { case once, always, reject }
    var id: String
    var chat: String
    var action: String
    var resources: [String]
    var message: String?
    var canAlways: Bool

    init?(json: JSON) {
        guard let id = json["id"].text, let chat = json["sessionID"].text else { return nil }
        self.id = id
        self.chat = chat
        action = json["action"].text ?? "do something"
        resources = json["resources"].array.compactMap(\.text)
        message = json["message"].text
        canAlways = !json["save"].array.isEmpty
    }

    var title: String {
        switch action {
        case "shell", "bash": "Run this command?"
        case "edit", "write": "Change this file?"
        case "read": "Read this file?"
        case "webfetch": "Open this web page?"
        default: "Allow “\(action)”?"
        }
    }
}

/// The AI asks questions with ready-made answers.
struct AskForm: Identifiable, Equatable, Sendable {
    struct Option: Identifiable, Equatable, Sendable { var value, label: String; var about: String?; var id: String { value } }
    enum Kind: Equatable, Sendable { case text, number(whole: Bool), yesNo, one, many, link(URL) }
    struct Field: Identifiable, Equatable, Sendable {
        var key: String
        var title: String?
        var about: String?
        var kind: Kind
        var required: Bool
        var options: [Option]
        /// Own words are fine too.
        var custom: Bool
        var preset: JSON
        /// Shown only when these other answers match.
        var when: [(key: String, equal: Bool, value: JSON)]
        var id: String { key }

        static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.title == b.title && a.options == b.options && a.kind == b.kind }
    }

    var id: String
    var chat: String
    var title: String
    var fields: [Field]

    init?(json: JSON) {
        guard let id = json["id"].text, let chat = json["sessionID"].text else { return nil }
        self.id = id
        self.chat = chat
        title = json["title"].text ?? "A question for you"
        fields = json["fields"].array.compactMap { field -> Field? in
            guard let key = field["key"].text, field["hidden"].bool != true else { return nil }
            let options = field["options"].array.compactMap { option -> Option? in
                option["value"].text.map { Option(value: $0, label: option["label"].text ?? $0, about: option["description"].text) }
            }
            let kind: Kind
            switch field["type"].string {
            case "number": kind = .number(whole: false)
            case "integer": kind = .number(whole: true)
            case "boolean": kind = .yesNo
            case "multiselect": kind = .many
            case "external":
                guard let url = field["url"].text.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme) else { return nil }
                kind = .link(url)
            default: kind = options.isEmpty ? .text : .one
            }
            return Field(
                key: key, title: field["title"].text, about: field["description"].text, kind: kind, required: field["required"].bool ?? false,
                options: options, custom: field["custom"].bool ?? false, preset: field["default"],
                when: field["when"].array.compactMap { rule in rule["key"].text.map { (key: $0, equal: rule["op"].string != "neq", value: rule["value"]) } }
            )
        }
    }

    func shown(_ answers: [String: JSON]) -> [Field] {
        fields.filter { field in field.when.allSatisfy { ((answers[$0.key] ?? .null) == $0.value) == $0.equal } }
    }

    /// Whether everything that must be filled in is.
    func isComplete(_ answers: [String: JSON]) -> Bool {
        shown(answers).allSatisfy { field in
            if case .link = field.kind { return true }
            return !field.required || !Self.isEmpty(answers[field.key])
        }
    }

    static func isEmpty(_ answer: JSON?) -> Bool {
        switch answer {
        case nil, .null, .string(""), .array([]): true
        default: false
        }
    }

    /// Only the visible, filled-in answers.
    func reply(_ answers: [String: JSON]) -> [String: JSON] {
        Dictionary(uniqueKeysWithValues: Set(shown(answers).map(\.key)).compactMap { key in
            Self.isEmpty(answers[key]) ? nil : answers[key].map { (key, $0) }
        })
    }
}

/// A file on its way to the server.
struct Upload: Identifiable, Equatable, Sendable {
    let id = UUID()
    var name: String
    var mime: String
    var data: Data
    var isPicture: Bool { mime.hasPrefix("image/") }
    var uri: String { "data:\(mime);base64,\(data.base64EncodedString())" }
    var json: JSON { ["uri": .string(uri), "name": .string(name)] }
}

/// Message IDs as OpenCode makes them: later ones sort after earlier ones.
enum MessageID {
    private static let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

    static func make(at date: Date = .now) -> String {
        let value = (UInt64(date.timeIntervalSince1970 * 1000) &* 0x1000 &+ 1) & 0xFFFF_FFFF_FFFF
        let time = String(value, radix: 16)
        return "msg_" + String(repeating: "0", count: 12 - time.count) + time + String((0..<14).map { _ in letters.randomElement()! })
    }
}
