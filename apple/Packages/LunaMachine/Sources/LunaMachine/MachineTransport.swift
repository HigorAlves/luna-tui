import Foundation
import LunaNetworking

/// How a request reaches the machine. `MachineSession` in the app; a script in tests.
public protocol MachineTransport: Sendable {
    /// One request, its whole answer.
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// A request whose answer is a stream of lines (Server-Sent Events): every line, empty ones
    /// included, since an empty line ends an event. The status comes first.
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

/// The machine's transport: LunaNetworking's ephemeral session (no cookies, no cache on disk) with
/// a 30 s request timeout. The machine never redirects, and a redirect would carry the token along,
/// maybe to another host or to http: none is followed, and its status comes back as the answer.
public struct MachineSession: MachineTransport {
    private let transport = URLSessionTransport(.init(requestTimeout: 30, followsRedirects: false))

    public init() {}

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await transport.send(request)
    }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        try await transport.lines(for: request)
    }
}
