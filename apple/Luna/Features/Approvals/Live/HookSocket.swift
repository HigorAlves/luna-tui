import Foundation
import Darwin
import LunaRuntime

/// The mod's socket: takes connections for as long as Luna runs, each on a thread of its
/// own (a held permission request keeps its connection open for minutes), reads one HTTP
/// request off it and hands it on. The retired luna-hook relay, which opens with `{`, is
/// answered at once with no decision.
final class HookSocket: @unchecked Sendable {
    private let path: String
    private let nbLog: @Sendable (String) -> Void
    private let onRequest: @Sendable (_ fd: Int32, _ request: HTTPRequest) -> Void

    init(path: String, log: @escaping @Sendable (String) -> Void,
         onRequest: @escaping @Sendable (Int32, HTTPRequest) -> Void) {
        self.path = path
        self.nbLog = log
        self.onRequest = onRequest
    }

    /// Listens on its own thread.
    func start() { Thread.detachNewThread { self.listen() } }

    /// Answers the mod's request and closes its connection.
    static func respond(fd: Int32, status: Int, body: String) {
        UnixSocket.write(HTTPRequest.response(status: status, body: body), to: fd)
        close(fd)
    }

    /// Takes connections for as long as Luna runs, each on a thread of its
    /// own: a held permission request keeps its connection open for minutes.
    private func listen() {
                // Truncated, the socket would land at a path no client looks for.
        guard HookServer.fitsSocketPath(path) else {
            nbLog("Socket path too long (\(path.utf8.count) bytes): \(path)")
            return
        }
        guard let listener = UnixSocket.listen(at: path) else {
            nbLog("Could not listen on \(path)")
            return
        }
        while case let connection = accept(listener, nil, nil), connection >= 0 {
            Thread.detachNewThread { self.handleClient(fd: connection) }
        }
    }

    private func handleClient(fd: Int32) {
        // Another user's process is answered nothing.
        guard UnixSocket.isUsers(fd) else { close(fd); return }
        var opening = [UInt8](repeating: 0, count: 4096)
        let count = recv(fd, &opening, opening.count, 0)
        guard count > 0 else { close(fd); return }
        if HookServer.isLegacyRelay(firstByte: opening[0]) {
            answerLegacyRelay(fd: fd)
        } else {
            handleHTTP(fd: fd, raw: Data(opening.prefix(count)))
        }
    }

    /// A settings.json that still runs luna-hook keeps calling. Answer at once
    /// with no decision — the relay prints nothing and Claude Code carries on
    /// in the terminal — rather than leave a permission request waiting two
    /// minutes. Settings → Mod offers to remove the old hooks.
    private func answerLegacyRelay(fd: Int32) {
        UnixSocket.write(Data("{}\n".utf8), to: fd)
        close(fd)
        Task { @MainActor in
            guard !self.loggedLegacyRelay else { return }
            self.loggedLegacyRelay = true
            self.nbLog("luna-hook is still installed in settings.json; answered with no decision")
        }
    }

    @MainActor private var loggedLegacyRelay = false

    /// Reads the whole request (up to a cap), then hands it on.
    private func handleHTTP(fd: Int32, raw: Data) {
        var raw = raw
        var chunk = [UInt8](repeating: 0, count: 65536)
        var parsed = HTTPRequest.parse(raw)
        // The cap matters only for /v1/permission, which carries a whole tool
        // input (a Write's file): events arrive trimmed to the fields
        // `processEvent` reads. Anything near it is not the mod.
        while parsed == .incomplete, raw.count < 4 << 20 {
            let count = recv(fd, &chunk, chunk.count, 0)
            guard count > 0 else { break }
            raw.append(contentsOf: chunk.prefix(count))
            parsed = HTTPRequest.parse(raw)
        }
        guard case .complete(let request) = parsed else {
            Self.respond(fd: fd, status: 400, body: "{}")
            return
        }

        onRequest(fd, request)
    }
}
