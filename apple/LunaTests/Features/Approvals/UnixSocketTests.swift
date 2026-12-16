import Testing
import Foundation
import Darwin
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime

/// The socket under the mod's HTTP, on a path of its own.
struct UnixSocketTests {

    @Test func whatIsWrittenArrivesWholeOnTheOtherEnd() throws {
        let path = "/tmp/luna-test-\(getpid())-\(UInt16.random(in: 0...UInt16.max)).sock"
        defer { unlink(path) }
        #expect(HookServer.fitsSocketPath(path))
        let listener = try #require(UnixSocket.listen(at: path))
        defer { close(listener) }

        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(client) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(connected == 0)
        let server = accept(listener, nil, nil)
        #expect(server >= 0)

        // More than one send's worth, so the loop has to carry on.
        let sent = Data((0..<300_000).map { UInt8($0 % 251) })
        let writer = Thread { UnixSocket.write(sent, to: server); close(server) }
        writer.start()
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while case let count = recv(client, &chunk, chunk.count, 0), count > 0 { received.append(contentsOf: chunk.prefix(count)) }
        #expect(received == sent)
    }

    @Test func aPathThatCannotBeBoundGivesNoSocket() {
        #expect(UnixSocket.listen(at: "/no/such/folder/luna.sock") == nil)
    }
}
