import Foundation

// MARK: - LoginShell
// Runs command-line tools the way the user's terminal would find them. A GUI
// app does not inherit the shell's PATH, so `claude` from npm or `gh` from
// Homebrew are invisible to it; the login shell knows where they are.
// Direct build only in practice: a sandboxed app cannot start other programs.

public enum LoginShell {

    public struct Output: Sendable {
        public var exitCode: Int32
        public var stdout: String
        public var stderr: String

        public init(exitCode: Int32, stdout: String, stderr: String) {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    /// Where the login shell finds `tool`, and the shell's PATH to run it with.
    /// `fallbacks` are tried when the shell cannot be asked.
    public static func locate(_ tool: String, fallbacks: [String] = []) async -> (url: URL?, path: String?) {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var url: URL?, path: String?
        // Tagged, because a login shell may print a banner of its own.
        if let out = await run(URL(fileURLWithPath: shell),
                               ["-lc", #"printf '\nLUNA_PATH=%s\nLUNA_TOOL=%s\n' "$PATH" "$(command -v "$1")""#, "luna", tool],
                               path: nil, timeout: 10) {
            let found = tagged(out.stdout)
            path = found["LUNA_PATH"]
            if let hit = found["LUNA_TOOL"], hit.hasPrefix("/") { url = URL(fileURLWithPath: hit) }
        }
        if url == nil {
            url = fallbacks.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        }
        return (url, path)
    }

    /// `KEY=value` lines out of noisier output.
    public static func tagged(_ output: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in output.split(separator: "\n") where line.hasPrefix("LUNA_") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let value = String(line[line.index(after: eq)...])
            if !value.isEmpty { found[String(line[..<eq])] = value }
        }
        return found
    }

    /// Runs `executable` without a shell, with `path` as PATH, in `cwd` when
    /// given, `input` on its stdin, and gives up after `timeout`. Nil when it cannot start.
    public static func run(_ executable: URL, _ arguments: [String], path: String?,
                    timeout: TimeInterval, environment extra: [String: String] = [:], cwd: URL? = nil,
                    input: Data? = nil, base: [String: String] = ProcessInfo.processInfo.environment) async -> Output? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                if let cwd { process.currentDirectoryURL = cwd }
                var env = ChildEnvironment.withoutMachineToken(base)
                // node, for an npm install of claude, must be findable too.
                env["PATH"] = path ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                env["CI"] = "1"   // no interactive prompts, no colour
                env.merge(extra) { $1 }
                process.environment = env
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                let stdin = input.map { _ in Pipe() }
                process.standardInput = stdin ?? FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(returning: nil)
                    return
                }
                if let stdin, let input {
                    // Written apart from the reads: a long prompt must not wait on a full stdout.
                    DispatchQueue.global().async {
                        try? stdin.fileHandleForWriting.write(contentsOf: input)
                        try? stdin.fileHandleForWriting.close()
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning { process.terminate() }
                }
                // Both pipes drain at once: a full stderr must not stall stdout.
                nonisolated(unsafe) var stderr = Data()
                let drained = DispatchGroup()
                drained.enter()
                DispatchQueue.global().async {
                    stderr = err.fileHandleForReading.readDataToEndOfFile()
                    drained.leave()
                }
                let stdout = out.fileHandleForReading.readDataToEndOfFile()
                drained.wait()
                process.waitUntilExit()
                continuation.resume(returning: Output(exitCode: process.terminationStatus,
                                                      stdout: String(decoding: stdout, as: UTF8.self),
                                                      stderr: String(decoding: stderr, as: UTF8.self)))
            }
        }
    }
}
