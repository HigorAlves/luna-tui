import Foundation
import LunaNetworking
import LunaCore

/// Performs one HTTP request. Injected by `IntegrationDriver` so a source can be
/// driven in a test with no network.
struct IntegrationFetch: Sendable {
    /// Returns the body and the HTTP status code.
    let perform: @Sendable (URLRequest) async throws -> (Data, Int)

    /// An ephemeral session (LunaNetworking): no cookies, no disk cache.
    static let transport = URLSessionTransport()

    static let live: IntegrationFetch = {
        let transport = IntegrationFetch.transport
        return IntegrationFetch(perform: { request in
            let (body, response) = try await transport.send(request)
            return (body, response.statusCode)
        })
    }()

    /// Fetches and requires HTTP 200, throwing `IntegrationError.status` otherwise.
    func json(_ request: URLRequest) async throws -> Data {
        let (data, code) = try await perform(request)
        guard code == 200 else { throw IntegrationError.status(code) }
        return data
    }
}

/// A non-200 response. The driver turns this into the user-facing message.
enum IntegrationError: Error {
    case status(Int)
}

/// What actually differs between the integration pollers.
///
/// Everything they used to each carry a copy of — a `DispatchSourceTimer` on a
/// global background queue, the `KeychainStore` gate, `URLSession.dataTask`, the
/// HTTP-status-to-message ladder and a `DispatchQueue.main.async` hand-off —
/// lives once in `IntegrationDriver`.
///
/// `load` takes the fetch rather than returning a single request because the APIs
/// can differ in shape. That variation is the part worth keeping per-integration;
/// the scheduling around it is not.
///
/// Conformers are stateless namespaces and their parsing is `static` and pure, so
/// it is directly unit-testable — the pattern `CalendarService` and `UsageTracker`
/// already follow and the pollers never got. `SendableMetatype` (Swift 6.2) is
/// what lets the driver reference `S.Type` from inside its polling `Task`.
protocol IntegrationSource: SendableMetatype {
    /// Everything one poll produces. Often `[Item]`, but a source's may be a whole
    /// snapshot, so it is not forced into a list.
    associatedtype Payload: Sendable

    /// Identity, including the Keychain item this integration reads.
    static var integration: Integration { get }

    /// Seconds before the first poll. Each integration keeps its own stagger so
    /// seven pollers do not all fire at launch.
    static var startDelay: TimeInterval { get }

    /// Seconds between polls.
    static var interval: TimeInterval { get }

    /// Issues however many requests this API needs. Returning nil means "the body
    /// was not a shape I recognise", which leaves the last good data in place.
    static func load(token: String, fetch: IntegrationFetch) async throws -> Payload?

    /// Commits a successful poll.
    @MainActor static func apply(_ payload: Payload)

    /// Reports an error, or clears it with nil. Sources whose UI has no error
    /// surface implement this as a no-op.
    @MainActor static func report(_ error: String?)

    /// The token a poll uses; nil skips the poll. The Keychain item by default.
    static func credential() async -> String?
}

extension IntegrationSource {
    static func credential() async -> String? { integration.keychainKey.flatMap { KeychainStore.shared.get($0) } }

    /// Writes a poll's result only where it differs from what is there. Most
    /// polls bring back what the last one did, and an `@Observable` write
    /// notifies the property's observers whether or not the value changed.
    @MainActor static func commit<Value: Equatable>(_ value: Value,
                                                    to keyPath: ReferenceWritableKeyPath<IslandState, Value>,
                                                    in state: IslandState = .shared) {
        if state[keyPath: keyPath] != value { state[keyPath: keyPath] = value }
    }
}

// MARK: - Reading a service's JSON

/// How a source reads a response body: `Decodable` types shaped like the part
/// of the API it uses, with the services' snake_case keys read as camelCase.
enum WireJSON {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }

    /// An RFC 3339 timestamp. The services write it with milliseconds or
    /// without, sometimes in the same response.
    static func date(_ text: String) -> Date? {
        if let precise = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return precise }
        return try? Date.ISO8601FormatStyle().parse(text)
    }
}

/// A JSON array where a row that does not decode is left out rather than
/// failing the list: one odd row must not empty a card.
struct Rows<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: any Decoder) throws {
        var array = try decoder.unkeyedContainer()
        var kept: [Element] = []
        while !array.isAtEnd {
            if let element = try? array.decode(Element.self) {
                kept.append(element)
            } else {
                // A failed decode leaves the cursor where it was; this moves it on.
                _ = try? array.decode(Anything.self)
            }
        }
        elements = kept
    }

    private struct Anything: Decodable {
        init(from decoder: any Decoder) {}
    }
}
