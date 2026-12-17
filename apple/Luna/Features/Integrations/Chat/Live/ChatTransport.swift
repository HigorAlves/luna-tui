import Foundation
import LunaNetworking

/// Sends one request and hands back what came. Injected, so a test answers
/// from canned responses and nothing reaches the network.
struct ChatTransport: Sendable {
    let send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// URLSession, ephemeral: no cookie jar, no cache on disk. Message text
    /// is read when shown and never kept, not even by the URL cache.
    static let live = ChatTransport(URLSessionTransport())

    init(send: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) { self.send = send }

    init(_ transport: any HTTPTransport) { self.send = { try await transport.send($0) } }

    /// This seam as a `LunaNetworking` transport.
    var http: any HTTPTransport { ClosureTransport(send) }
}

extension ChatTransport {
    /// `URLSearchParams`'s encoding (`Form` in LunaNetworking).
    static func form(_ pairs: [(String, String)]) -> String { Form.encode(pairs) }
}
