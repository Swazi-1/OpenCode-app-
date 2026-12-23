import Foundation

/// Any JSON value. The server's answers are read field by field, so a new or missing field never breaks the app.
enum JSON: Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    init(data: Data) throws {
        self.init(any: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
    }

    private init(any: Any) {
        switch any {
        case let text as String: self = .string(text)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let list as [Any]: self = .array(list.map(JSON.init(any:)))
        case let fields as [String: Any]: self = .object(fields.mapValues(JSON.init(any:)))
        default: self = .null
        }
    }

    subscript(key: String) -> JSON {
        if case let .object(fields) = self { return fields[key] ?? .null }
        return .null
    }

    var string: String? { if case let .string(text) = self { text } else { nil } }
    /// Text that isn't empty.
    var text: String? { string.flatMap { $0.isEmpty ? nil : $0 } }
    var double: Double? { if case let .number(number) = self { number } else { nil } }
    var int: Int? { double.flatMap { Int(exactly: $0.rounded()) } }
    var bool: Bool? { if case let .bool(flag) = self { flag } else { nil } }
    var array: [JSON] { if case let .array(list) = self { list } else { [] } }
    var object: [String: JSON] { if case let .object(fields) = self { fields } else { [:] } }
    var isNull: Bool { self == .null }

    private var any: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(flag): return flag
        case let .number(number):
            if let whole = Int64(exactly: number) { return whole }
            return number
        case let .string(text): return text
        case let .array(list): return list.map(\.any)
        case let .object(fields): return fields.mapValues(\.any)
        }
    }

    var data: Data { (try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("null".utf8) }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
}
