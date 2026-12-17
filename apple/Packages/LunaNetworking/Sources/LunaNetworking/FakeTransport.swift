import Foundation
import LunaCore

/// A transport that answers from a script and remembers what it was asked. For tests: nothing
/// reaches the network.
public final class FakeTransport: HTTPTransport, @unchecked Sendable {
    public struct Answer: Sendable {
        public var status: Int
        public var body: Data
        public var headers: [String: String]
        /// Throws this instead of answering.
        public var failure: URLError.Code?

        public init(status: Int = 200, body: Data = Data(), headers: [String: String] = [:], failure: URLError.Code? = nil) {
            self.status = status
            self.body = body
            self.headers = headers
            self.failure = failure
        }

        public static func json(_ value: JSONValue, status: Int = 200, headers: [String: String] = [:]) -> Answer {
            Answer(status: status, body: (try? JSONEncoder().encode(value)) ?? Data(), headers: headers)
        }

        public static func text(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Answer {
            Answer(status: status, body: Data(text.utf8), headers: headers)
        }

        public static func drop(_ code: URLError.Code) -> Answer { Answer(failure: code) }
    }

    private let lock = NSLock()
    private var queue: [Answer]
    private var seen: [URLRequest] = []
    private let route: (@Sendable (URLRequest) -> Answer?)?

    /// Answers in order, then a 500 when the script runs out; `route` answers first when it
    /// returns one.
    public init(_ answers: [Answer] = [], route: (@Sendable (URLRequest) -> Answer?)? = nil) {
        queue = answers
        self.route = route
    }

    public func enqueue(_ answer: Answer) { lock.withLock { queue.append(answer) } }

    public var requests: [URLRequest] { lock.withLock { seen } }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let answer: Answer = lock.withLock {
            seen.append(request)
            if let routed = route?(request) { return routed }
            return queue.isEmpty ? Answer(status: 500, body: Data("queue empty".utf8)) : queue.removeFirst()
        }
        if let failure = answer.failure { throw URLError(failure) }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
        return (answer.body, response)
    }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (data, response) = try await send(request)
        let text = String(decoding: data, as: UTF8.self)
        return (response, AsyncThrowingStream { continuation in
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) { continuation.yield(String(line)) }
            continuation.finish()
        })
    }
}
