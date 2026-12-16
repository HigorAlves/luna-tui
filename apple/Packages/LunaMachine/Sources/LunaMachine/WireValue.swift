import Foundation

/// Any JSON, kept as it came: a patch's values, an outbox entry's payload.
public enum WireValue: Codable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String)
    /// A whole number past `Int`, which a double would round.
    case big(Decimal)
    case array([WireValue])
    case object([String: WireValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) {
            if d.rounded() == d, let whole = try? c.decode(Decimal.self) { self = .big(whole) } else { self = .double(d) }
        }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([WireValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: WireValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .big(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// JSON has one kind of number: 25.0 is written 25 and read back an integer, so they are equal.
extension WireValue: Equatable {
    public static func == (a: WireValue, b: WireValue) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case (.bool(let x), .bool(let y)): x == y
        case (.string(let x), .string(let y)): x == y
        case (.array(let x), .array(let y)): x == y
        case (.object(let x), .object(let y)): x == y
        case (.int(let x), .int(let y)): x == y
        case (.double(let x), .double(let y)): x == y
        case (.big(let x), .big(let y)): x == y
        case (.int(let i), .double(let d)), (.double(let d), .int(let i)): Int(exactly: d) == i
        case (.big(let n), .double(let d)), (.double(let d), .big(let n)): NSDecimalNumber(decimal: n).doubleValue == d
        default: false
        }
    }
}

extension WireValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: WireValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, WireValue)...) { self = .object(Dictionary(elements) { _, last in last }) }
}

extension WireValue {
    /// The value read as a type.
    public func decoded<T: Decodable>(as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
    }

    /// Anything that encodes, as JSON.
    public init<T: Encodable>(encoding value: T) throws {
        self = try JSONDecoder().decode(WireValue.self, from: JSONEncoder().encode(value))
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
}
