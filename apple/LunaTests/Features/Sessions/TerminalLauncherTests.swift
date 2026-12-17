import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Run in terminal (Labs: Session tools, pin 23): a shell fence's command
/// typed into your terminal in the session's folder, never run: ↩ is yours.
struct TerminalLauncherTests {
    @Test func shellFencesOfferIt() {
        for lang in ["sh", "bash", "zsh", "console", "SH"] { #expect(TerminalLauncher.offers(language: lang)) }
        for lang in ["swift", "js", nil, "text"] as [String?] { #expect(!TerminalLauncher.offers(language: lang)) }
    }

    @Test func theCommandIsOneLineAndNeverEndsInAReturn() {
        #expect(TerminalLauncher.command(from: "claude plugin test plugin/luna\n", language: "sh") == "claude plugin test plugin/luna")
        #expect(TerminalLauncher.command(from: "# build\ncd apple\nxcodegen\n\n", language: "bash") == "cd apple && xcodegen")
        #expect(TerminalLauncher.command(from: "swift build \\\n  -c release", language: "zsh") == "swift build -c release")
        #expect(TerminalLauncher.command(from: "$ npm test\nok 3 tests\n$ npm run lint", language: "console") == "npm test && npm run lint",
                "a console's prompted lines only")
        #expect(TerminalLauncher.command(from: "\n# only a comment\n", language: "sh") == nil)
        #expect(TerminalLauncher.command(from: "echo a\u{07}b", language: "sh") == nil, "no control characters")
    }

    @Test func zshTypesItWithoutRunningIt() {
        // The shell's own `print -z` puts the words on the next prompt: typed, waiting for ↩.
        #expect(TerminalLauncher.typedLine(folder: "/Users/me/my repo", command: "echo 'hi'")
                == "cd '/Users/me/my repo' && print -z -- 'echo '\\''hi'\\'''")
    }

    @Test func eachTerminalHasItsWay() {
        let terminal = TerminalLauncher.plan(terminal: "com.apple.Terminal", folder: "/r", command: "ls", zsh: true)
        guard case .script(let source) = terminal else { Issue.record("Terminal goes by AppleScript"); return }
        #expect(source.contains("tell application \"Terminal\"") && source.contains("do script") && source.contains("print -z"))
        let iterm = TerminalLauncher.plan(terminal: "com.googlecode.iterm2", folder: "/r", command: "ls", zsh: false)
        guard case .script(let it) = iterm else { Issue.record("iTerm goes by AppleScript"); return }
        #expect(it.contains("newline no"), "typed, not run")
        #expect(!it.contains("print -z"))
        #expect(TerminalLauncher.plan(terminal: "com.apple.Terminal", folder: "/r", command: "ls", zsh: false) == .openAndCopy("com.apple.Terminal"),
                "no zsh: the folder opens and the command waits on the clipboard")
        #expect(TerminalLauncher.plan(terminal: "com.mitchellh.ghostty", folder: "/r", command: "ls", zsh: true) == .openAndCopy("com.mitchellh.ghostty"))
    }

    @Test func aQuoteInsideTheScriptIsEscaped() {
        let plan = TerminalLauncher.plan(terminal: "com.googlecode.iterm2", folder: "/r", command: "echo \"x\" \\ y", zsh: true)
        guard case .script(let source) = plan else { Issue.record("a script"); return }
        #expect(source.contains("echo \\\"x\\\" \\\\ y"))
    }

    @Test func theChosenTerminalOrTerminal() {
        #expect(TerminalLauncher.terminal(preferred: "com.googlecode.iterm2", installed: ["com.googlecode.iterm2"]) == "com.googlecode.iterm2")
        #expect(TerminalLauncher.terminal(preferred: "automatic", installed: ["com.mitchellh.ghostty", "com.apple.Terminal"]) == "com.mitchellh.ghostty")
        #expect(TerminalLauncher.terminal(preferred: "com.googlecode.iterm2", installed: []) == "com.apple.Terminal")
        #expect(TerminalLauncher.terminal(preferred: "com.microsoft.VSCode", installed: ["com.microsoft.VSCode"]) == "com.apple.Terminal",
                "an editor isn't a terminal to type into")
    }
}
