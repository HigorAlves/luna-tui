import Foundation
import Testing
@testable import LunaRuntime

@Suite struct LineSplittingTests {
    @Test func wholeLinesComeOutAndTheRestIsCarried() {
        var carry = ""
        #expect(LineProcess.split(Data("one\ntwo\nthr".utf8), carry: &carry) == ["one", "two"])
        #expect(carry == "thr")
        #expect(LineProcess.split(Data("ee\n".utf8), carry: &carry) == ["three"])
        #expect(carry == "")
    }

    @Test func emptyLinesAreDropped() {
        var carry = ""
        #expect(LineProcess.split(Data("a\n\n\nb\n".utf8), carry: &carry) == ["a", "b"])
    }

    @Test func aLineSplitAcrossReadsIsWholeAgain() {
        var carry = ""
        #expect(LineProcess.split(Data("hel".utf8), carry: &carry).isEmpty)
        #expect(LineProcess.split(Data("lo\n".utf8), carry: &carry) == ["hello"])
    }

    @Test func theEnvironmentDropsTheMachineTokenAndEmptyValues() {
        let env = LineProcess.environment(
            adding: ["KEEP": "1", "GONE": "", "EXTRA": "x"],
            to: [ChildEnvironment.machineTokenKey: "secret", "GONE": "was", "PATH": "/bin"])
        #expect(env == ["KEEP": "1", "EXTRA": "x", "PATH": "/bin"])
    }
}

@Suite struct LineProcessRunTests {
    @Test func aChildsLinesArriveAndItsExitIsKnown() async throws {
        let process = LineProcess(executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["hello"],
                                  cwd: URL(fileURLWithPath: "/tmp"), environment: ["PATH": "/usr/bin:/bin"])
        try process.run()
        var seen: [String] = []
        for await line in process.lines { seen.append(line) }
        #expect(seen == ["hello"])
    }
}

@Suite struct LoginShellTests {
    @Test func taggedReadsOnlyLunasLines() {
        let out = "welcome banner\nLUNA_PATH=/a:/b\nLUNA_TOOL=/usr/bin/claude\nLUNA_EMPTY=\nPATH=/ignored\n"
        #expect(LoginShell.tagged(out) == ["LUNA_PATH": "/a:/b", "LUNA_TOOL": "/usr/bin/claude"])
    }

    @Test func aValueMayContainAnEqualsSign() {
        #expect(LoginShell.tagged("LUNA_X=a=b\n") == ["LUNA_X": "a=b"])
    }

    @Test func runCapturesStdoutAndTheExitCode() async throws {
        let out = try #require(await LoginShell.run(URL(fileURLWithPath: "/bin/echo"), ["hi"], path: nil, timeout: 10))
        #expect(out.exitCode == 0)
        #expect(out.stdout == "hi\n")
    }

    @Test func runFeedsStdinAndHandsOverNoMachineToken() async throws {
        let out = try #require(await LoginShell.run(
            URL(fileURLWithPath: "/bin/cat"), [], path: nil, timeout: 10, input: Data("piped".utf8),
            base: [ChildEnvironment.machineTokenKey: "secret"]))
        #expect(out.stdout == "piped")
        let env = try #require(await LoginShell.run(URL(fileURLWithPath: "/usr/bin/env"), [], path: "/bin", timeout: 10,
                                                    base: [ChildEnvironment.machineTokenKey: "secret"]))
        #expect(!env.stdout.contains("MACHINE_API_TOKEN"))
        #expect(env.stdout.contains("PATH=/bin"))
    }

    @Test func aMissingProgramIsNil() async {
        #expect(await LoginShell.run(URL(fileURLWithPath: "/nonexistent/tool"), [], path: nil, timeout: 5) == nil)
    }
}

@Suite struct HTTPRequestTests {
    private func raw(_ text: String) -> Data { Data(text.utf8) }

    @Test func aCompleteRequestIsParsed() {
        let body = #"{"a":1}"#
        let text = "POST /v1/event HTTP/1.1\r\nHost: luna\r\nContent-Length: \(body.utf8.count)\r\nX-Thing:  yes \r\n\r\n\(body)"
        guard case .complete(let request) = HTTPRequest.parse(raw(text)) else { Issue.record("not complete"); return }
        #expect(request.method == "POST")
        #expect(request.path == "/v1/event")
        #expect(request.headers["x-thing"] == "yes")
        #expect(request.body == Data(body.utf8))
    }

    @Test func aMissingBlankLineOrBodyNeedsMoreBytes() {
        #expect(HTTPRequest.parse(raw("GET / HTTP/1.1\r\nHost: x\r\n")) == .incomplete)
        #expect(HTTPRequest.parse(raw("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc")) == .incomplete)
    }

    @Test func aBadRequestLineOrLengthIsInvalid() {
        #expect(HTTPRequest.parse(raw("NONSENSE\r\n\r\n")) == .invalid)
        #expect(HTTPRequest.parse(raw("GET / FTP/1.0\r\n\r\n")) == .invalid)
        #expect(HTTPRequest.parse(raw("POST / HTTP/1.1\r\nContent-Length: x\r\n\r\n")) == .invalid)
    }

    @Test func bytesPastTheLengthAreNotTheBody() {
        guard case .complete(let request) = HTTPRequest.parse(raw("POST / HTTP/1.1\r\nContent-Length: 2\r\n\r\nabcd")) else {
            Issue.record("not complete"); return
        }
        #expect(request.body == Data("ab".utf8))
    }

    @Test func aResponseSaysItsLengthAndClosesTheConnection() {
        let text = String(decoding: HTTPRequest.response(status: 404, body: "{}"), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(text.contains("Connection: close"))
        #expect(text.hasSuffix("\r\n\r\n{}"))
    }
}
