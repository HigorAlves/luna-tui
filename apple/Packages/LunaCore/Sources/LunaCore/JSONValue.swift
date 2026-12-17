import Foundation

/// Any JSON value, kept as it came. Claude's turns carry web-search blocks Luna
/// does not read; they go back to the API in the next request untouched.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let flag = try? value.decode(Bool.self) {
            self = .bool(flag)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let text = try? value.decode(String.self) {
            self = .string(text)
        } else if let items = try? value.decode([JSONValue].self) {
            self = .array(items)
        } else {
            self = .object(try value.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let flag): try value.encode(flag)
        // A whole number goes back without a decimal point, as it came.
        case .number(let number) where number == number.rounded() && abs(number) < 1e15: try value.encode(Int64(number))
        case .number(let number): try value.encode(number)
        case .string(let text): try value.encode(text)
        case .array(let items): try value.encode(items)
        case .object(let fields): try value.encode(fields)
        }
    }

    public subscript(field: String) -> JSONValue? {
        if case .object(let fields) = self { fields[field] } else { nil }
    }

    public var string: String? {
        if case .string(let text) = self { text } else { nil }
    }

    /// A text content block, as the Messages API takes it.
    public static func text(_ text: String) -> JSONValue {
        ["type": "text", "text": .string(text)]
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral text: String) { self = .string(text) }
    public init(dictionaryLiteral fields: (String, JSONValue)...) { self = .object(Dictionary(uniqueKeysWithValues: fields)) }
    public init(arrayLiteral items: JSONValue...) { self = .array(items) }
}

// MARK: - Reading and wrapping

extension JSONValue {
    public var int: Int? {
        if case .number(let n) = self, n.rounded() == n, abs(n) < 9.0e15 { Int(n) } else { nil }
    }
    public var double: Double? {
        if case .number(let n) = self { n } else { nil }
    }
    public var bool: Bool? {
        if case .bool(let b) = self { b } else { nil }
    }
    public var array: [JSONValue]? {
        if case .array(let items) = self { items } else { nil }
    }

    /// `JSONSerialization`'s objects, as values. Unknown types become null.
    public static func wrap(_ object: [String: Any]) -> [String: JSONValue] { object.mapValues(JSONValue.init(any:)) }

    public init(any: Any) {
        switch any {
        case let s as String: self = .string(s)
        // JSONSerialization hands booleans as CFBoolean numbers: tell them apart first.
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): self = .bool(n.boolValue)
        case let n as NSNumber: self = .number(n.doubleValue)
        case let a as [Any]: self = .array(a.map(JSONValue.init(any:)))
        case let d as [String: Any]: self = .object(d.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }
}

extension JSONValue: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
}
