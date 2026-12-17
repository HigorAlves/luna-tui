import Foundation

/// A string enum that reads a value it doesn't know as `unknown` instead of failing the whole
/// answer: a newer machine may add a case before this build knows it.
public protocol LenientEnum: RawRepresentable, Codable, Sendable, Hashable where RawValue == String {
    static var unknown: Self { get }
}

extension LenientEnum {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

extension KeyedDecodingContainer {
    /// A field that may be missing, null or of a shape this build doesn't know: nil for each.
    public func lenient<T: Decodable>(_ type: T.Type = T.self, _ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    public func lenient<T: Decodable>(_ key: Key) -> T? { lenient(T.self, key) }

    /// A list, less what can't be read; empty when there is none.
    public func list<T: Decodable>(_ type: T.Type = T.self, _ key: Key) -> [T] { lenient(Lossy<T>.self, key)?.elements ?? [] }

    public func list<T: Decodable>(_ key: Key) -> [T] { list(T.self, key) }
}

/// A list that one unreadable element doesn't take with it.
public struct Lossy<Element: Decodable>: Decodable {
    public let elements: [Element]
    /// How many couldn't be read: a list with any isn't whole.
    public let unreadable: Int

    private struct Maybe: Decodable {
        let value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let all = try decoder.singleValueContainer().decode([Maybe].self)
        elements = all.compactMap(\.value)
        unreadable = all.count - elements.count
    }
}

extension Lossy: Equatable where Element: Equatable {}
extension Lossy: Sendable where Element: Sendable {}

/// An id the machine may write as a number or as text (GitHub's are numbers).
public struct WireID: Codable, Hashable, Sendable, CustomStringConvertible {
    public let text: String
    public init(_ text: String) { self.text = text }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self) { text = String(n) } else { text = try c.decode(String.self) }
    }
    /// As it came: a whole number is sent as one.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let n = Int(text), String(n) == text { try c.encode(n) } else { try c.encode(text) }
    }
    public var description: String { text }
}
