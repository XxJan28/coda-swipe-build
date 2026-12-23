import Foundation

/// Any JSON value, kept as it is: a plugin's private data on a song or a
/// playlist, handed back to it unchanged.
enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if value.isFinite, value.rounded() == value, abs(value) < 1e15 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// From a `JSONSerialization` value; nil for anything JSON cannot hold.
    init?(any value: Any?) {
        switch value {
        case nil, is NSNull: self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) } else { self = .number(number.doubleValue) }
        case let string as String: self = .string(string)
        case let array as [Any]:
            var items: [JSONValue] = []
            for item in array { guard let mapped = JSONValue(any: item) else { return nil }; items.append(mapped) }
            self = .array(items)
        case let object as [String: Any]:
            var items: [String: JSONValue] = [:]
            for (key, item) in object { guard let mapped = JSONValue(any: item) else { return nil }; items[key] = mapped }
            self = .object(items)
        default: return nil
        }
    }

    /// As a `JSONSerialization` value.
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return value.isFinite && value.rounded() == value && abs(value) < 1e15 ? Int(value) as Any : value
        case .string(let value): return value
        case .array(let value): return value.map(\.any)
        case .object(let value): return value.mapValues(\.any)
        }
    }

    var string: String? {
        switch self {
        case .string(let value): return value
        // A whole number past Int64 (or infinity) prints as a Double instead
        // of trapping in the conversion. 9e18 stays inside Int64.max.
        case .number(let value): return value.isFinite && value.rounded() == value && abs(value) <= 9e18 ? String(Int64(value)) : String(value)
        default: return nil
        }
    }

    var object: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
}

/// A plugin's private data on an item.
typealias PluginData = [String: JSONValue]

extension JSONValue {
    var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var double: Double? {
        switch self {
        case .number(let value): value
        case .string(let value): Double(value)
        default: nil
        }
    }
    /// Clamped to `Int` range: a finite but huge number (1e30 from a plugin
    /// or a server) must not trap the conversion. `Double(Int.max)` rounds
    /// up to 2^63, so the upper clamp steps one Double below it.
    var int: Int? {
        double.flatMap { $0.isFinite ? Int(min(max($0, Double(Int.min)), Double(Int.max).nextDown)) : nil }
    }
    var isNull: Bool { self == .null }

    subscript(key: String) -> JSONValue? { object?[key] }

    /// Encodes a Swift value through JSONSerialization.
    static func from(_ value: Any?) -> JSONValue { JSONValue(any: value) ?? .null }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
    init(nilLiteral: ()) { self = .null }
}
