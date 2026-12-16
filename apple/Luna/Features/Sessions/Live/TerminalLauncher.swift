import AppKit

/// Run in terminal (Labs: Session tools, the Ghostex study's pin 23): a
/// shell fence's command typed into the terminal chosen in Settings →
/// Sessions, in the session's folder, and never run: the return is the
/// user's to press. Terminal is told by AppleScript to `cd` there and put the
/// words on zsh's next prompt (`print -z`); iTerm writes them with
/// `newline no`; any other terminal opens on the folder with the command on
/// the clipboard. Automation is asked by macOS only from that click; never
/// in the test host, direct build only.
enum TerminalLauncher {
    enum Plan: Equatable, Sendable {
        case script(String)
        /// The terminal opened on the folder, the command copied.
        case openAndCopy(String)
    }

    nonisolated static let terminalApp = "com.apple.Terminal"
    nonisolated static let iTerm = "com.googlecode.iterm2"

    /// The fences whose code is a shell's.
    nonisolated static func offers(language: String?) -> Bool {
        ["sh", "bash", "zsh", "console", "shell"].contains(language?.lowercased() ?? "")
    }

    /// The command as one line: comments and blank lines out, `\` lines
    /// joined, several commands chained with `&&`, a console's prompted
    /// lines only. Nil when nothing is left or it holds a control character.
    nonisolated static func command(from code: String, language: String?) -> String? {
        var lines = code.components(separatedBy: "\n")
        if language?.lowercased() == "console" {
            lines = lines.filter { $0.hasPrefix("$ ") || $0.hasPrefix("% ") }.map { String($0.dropFirst(2)) }
        }
        var commands: [String] = [], pending = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if pending.isEmpty, line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasSuffix("\\") { pending += line.dropLast().trimmingCharacters(in: .whitespaces) + " "; continue }
            commands.append(pending + line)
            pending = ""
        }
        if !pending.isEmpty { commands.append(pending.trimmingCharacters(in: .whitespaces)) }
        let joined = commands.filter { !$0.isEmpty }.joined(separator: " && ")
        guard !joined.isEmpty, !joined.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return joined
    }

    /// `cd` to the folder, then the command on zsh's next prompt.
    nonisolated static func typedLine(folder: String, command: String) -> String {
        "cd \(quoted(folder)) && print -z -- \(quoted(command))"
    }

    nonisolated static func plan(terminal: String, folder: String, command: String, zsh: Bool) -> Plan {
        switch terminal {
        case terminalApp where zsh:
            return .script("""
            tell application "Terminal"
                activate
                do script "\(escaped(typedLine(folder: folder, command: command)))"
            end tell
            """)
        case iTerm:
            return .script("""
            tell application "iTerm"
                activate
                set w to (create window with default profile)
                tell current session of w
                    write text "\(escaped("cd " + quoted(folder)))"
                    write text "\(escaped(command))" newline no
                end tell
            end tell
            """)
        default:
            return .openAndCopy(terminal)
        }
    }

    /// The terminal chosen, when it is installed and one Luna can type into; else the first known one installed; else Terminal.
    nonisolated static func terminal(preferred: String?, installed: [String]) -> String {
        let typable = TerminalOpener.known.filter { $0 != "com.microsoft.VSCode" }
        if let preferred, typable.contains(preferred), installed.contains(preferred) { return preferred }
        if preferred == nil || preferred == "automatic", let first = typable.first(where: installed.contains) { return first }
        return terminalApp
    }

    private nonisolated static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private nonisolated static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - At work

    /// The click: the command typed into the terminal, in the folder. Nothing runs it.
    @MainActor
    static func run(_ command: String, in folder: URL) {
        guard !HookServer.isTestHost else { return }
        #if !APPSTORE
        let installed = TerminalOpener.known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        let target = terminal(preferred: SessionsSettings.live?.string(forKey: SessionsSettings.terminalKey), installed: installed)
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        switch plan(terminal: target, folder: folder.path, command: command, zsh: shell.hasSuffix("/zsh")) {
        case .script(let source):
            var failure: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&failure)
            if failure != nil { openAndCopy(target, folder: folder, command: command) }
        case .openAndCopy(let app):
            openAndCopy(app, folder: folder, command: command)
        }
        #endif
    }

    @MainActor
    private static func openAndCopy(_ app: String, folder: URL, command: String) {
        Pasteboard.copy(command)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
