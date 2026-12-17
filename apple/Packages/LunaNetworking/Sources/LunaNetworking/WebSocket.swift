import Foundation

/// One message on a socket.
public enum WebSocketMessage: Sendable, Equatable {
    case text(String)
    case data(Data)
}

/// An open WebSocket.
public protocol WebSocketConnection: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> WebSocketMessage
    func ping() async throws
    func close()
}

/// Opens sockets. `URLSessionWebSocketTransport` in the app, a script in tests.
public protocol WebSocketTransport: Sendable {
    func connect(to url: URL) async throws -> any WebSocketConnection
}

/// Sockets over an ephemeral session: nothing shared, nothing kept.
public struct URLSessionWebSocketTransport: WebSocketTransport {
    public init() {}

    public func connect(to url: URL) async throws -> any WebSocketConnection {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: url)
        task.resume()
        return URLSessionWebSocket(task: task, session: session)
    }
}

final class URLSessionWebSocket: WebSocketConnection, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession

    init(task: URLSessionWebSocketTask, session: URLSession) {
        self.task = task
        self.session = session
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> WebSocketMessage {
        switch try await task.receive() {
        case .string(let text): .text(text)
        case .data(let data): .data(data)
        @unknown default: .data(Data())
        }
    }

    func ping() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}
