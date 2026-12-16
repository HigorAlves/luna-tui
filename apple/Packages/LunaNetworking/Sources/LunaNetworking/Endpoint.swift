import Foundation
import LunaCore

/// One request, described: where, how, with what. `urlRequest()` makes the `URLRequest`.
public struct Endpoint: Sendable {
    public enum Body: Sendable {
        case none
        case data(Data, contentType: String)
        case json(JSONValue)
        /// `application/x-www-form-urlencoded`, as `URLSearchParams` writes it.
        case form([FormPair])
    }

    public struct FormPair: Sendable {
        public var name: String
        public var value: String
        public init(_ name: String, _ value: String) { self.name = name; self.value = value }
    }

    public var method: String
    /// An absolute URL.
    public var url: String
    public var query: [URLQueryItem]
    public var headers: [String: String]
    public var body: Body
    public var timeout: TimeInterval?

    public init(_ method: String = "GET", _ url: String, query: [URLQueryItem] = [], headers: [String: String] = [:],
                body: Body = .none, timeout: TimeInterval? = nil) {
        self.method = method
        self.url = url
        self.query = query
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    public static func get(_ url: String, query: [URLQueryItem] = [], headers: [String: String] = [:], timeout: TimeInterval? = nil) -> Endpoint {
        Endpoint("GET", url, query: query, headers: headers, timeout: timeout)
    }

    public static func post(_ url: String, body: Body, headers: [String: String] = [:], timeout: TimeInterval? = nil) -> Endpoint {
        Endpoint("POST", url, headers: headers, body: body, timeout: timeout)
    }

    public enum BuildError: Error, Equatable, Sendable { case notAURL(String) }

    public func urlRequest() throws -> URLRequest {
        guard var components = URLComponents(string: url) else { throw BuildError.notAURL(url) }
        if !query.isEmpty { components.queryItems = (components.queryItems ?? []) + query }
        guard let target = components.url else { throw BuildError.notAURL(url) }
        var request = URLRequest(url: target)
        if let timeout { request.timeoutInterval = timeout }
        request.httpMethod = method
        switch body {
        case .none: break
        case .data(let data, let contentType):
            request.httpBody = data
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        case .json(let value):
            request.httpBody = try JSONEncoder().encode(value)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .form(let pairs):
            request.httpBody = Data(Form.encode(pairs.map { ($0.name, $0.value) }).utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        // Explicit headers last: they win over the body's own.
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}

/// `URLSearchParams`'s encoding: letters, digits and `*-._` as they are, a space as `+`,
/// everything else percent-encoded.
public enum Form {
    public static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    private static func escape(_ text: String) -> String {
        (text.addingPercentEncoding(withAllowedCharacters: safe) ?? text).replacingOccurrences(of: "%20", with: "+")
    }

    private static let safe: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        set.insert(charactersIn: "*-._")
        return set
    }()
}
