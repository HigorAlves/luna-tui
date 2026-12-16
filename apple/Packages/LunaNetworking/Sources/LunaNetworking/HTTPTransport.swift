import Foundation

/// How a request reaches the network. `URLSessionTransport` in the app; `FakeTransport` in tests.
public protocol HTTPTransport: Sendable {
    /// One request, its whole answer.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// A request whose answer is a stream of lines (server-sent events): every line, empty ones
    /// included, since an empty line ends an event. The status comes first.
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

/// URLSession over an ephemeral configuration, and nothing else: no cookie jar, no cache on disk.
/// There is deliberately no initializer taking a session or a configuration, so no other kind can
/// be built. What Luna reads over HTTP (message text, tokens in headers) is never kept by the
/// system.
public struct URLSessionTransport: HTTPTransport {
    /// What may vary. None of it can weaken the session's privacy.
    public struct Options: Sendable, Equatable {
        public var requestTimeout: TimeInterval
        /// False answers a redirect with its own status instead of following it (a redirect would
        /// carry a token along, maybe to another host).
        public var followsRedirects: Bool
        public init(requestTimeout: TimeInterval = 60, followsRedirects: Bool = true) {
            self.requestTimeout = requestTimeout
            self.followsRedirects = followsRedirects
        }
    }

    private let session: URLSession
    private let followsRedirects: Bool

    public init(_ options: Options = Options()) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = options.requestTimeout
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
        self.followsRedirects = options.followsRedirects
    }

    /// True for every transport built here (nothing on disk, no shared cookie jar): a test pins it.
    public var isEphemeral: Bool {
        let c = session.configuration
        return (c.urlCache?.diskCapacity ?? 0) == 0 && c.httpCookieStorage !== HTTPCookieStorage.shared
    }

    private var delegate: (any URLSessionTaskDelegate)? { followsRedirects ? nil : NoRedirects() }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        var streaming = request
        streaming.timeoutInterval = .infinity
        let (bytes, response) = try await session.bytes(for: streaming, delegate: delegate)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        // `AsyncBytes.lines` drops empty lines, and an empty line is what ends an event: split by hand.
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                var line: [UInt8] = []
                do {
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") {
                            if line.last == UInt8(ascii: "\r") { line.removeLast() }
                            continuation.yield(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        } else {
                            line.append(byte)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// A transport made of one closure: the adapter for the app's older injected seams and for tests
/// that answer by hand.
public struct ClosureTransport: HTTPTransport {
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public init(_ handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await handler(request) }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (data, response) = try await handler(request)
        let text = String(decoding: data, as: UTF8.self)
        return (response, AsyncThrowingStream { continuation in
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) { continuation.yield(String(line)) }
            continuation.finish()
        })
    }
}
