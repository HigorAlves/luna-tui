import Foundation
import Network
import Testing
@testable import LunaMachine

/// The token rides in a header a redirect would carry along, maybe to another host or to http: none
/// is followed, by the transport itself, against a real HTTP answer on this Mac.
@Suite struct RedirectTests {
    @Test func neitherAReadNorTheStreamFollowsARedirect() async throws {
        let server = try await RedirectingServer.start()
        defer { server.stop() }
        let transport = MachineSession()
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/from")!)
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let (_, read) = try await transport.data(for: request)
        #expect(read.statusCode == 307)
        let (stream, _) = try await transport.lines(for: request)
        #expect(stream.statusCode == 307)
        #expect(server.paths == ["/from", "/from"])
    }
}

/// Answers every request with a redirect to /elsewhere on itself, and keeps the paths asked.
private final class RedirectingServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "redirecting")
    private let lock = NSLock()
    private var asked: [String] = []
    var paths: [String] { lock.withLock { asked } }
    var port: UInt16 { listener.port!.rawValue }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> RedirectingServer {
        let server = try RedirectingServer()
        server.listener.newConnectionHandler = { server.answer($0) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready: server.listener.stateUpdateHandler = nil; c.resume()
                case .failed(let error): server.listener.stateUpdateHandler = nil; c.resume(throwing: error)
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() { listener.cancel() }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, _ in
            let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
            lock.withLock { asked.append(path) }
            let answer = "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(port)/elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
