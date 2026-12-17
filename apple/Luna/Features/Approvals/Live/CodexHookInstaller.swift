import Foundation

/// Settings → Mod → Codex in a terminal (Labs: Session tools, direct build):
/// Luna's handlers in Codex's `hooks.json` (`CodexHooks`), and the bridge they
/// run copied beside Luna's socket. Install and Remove are the user's click
/// on an edit they saw (`ConfigEdit`: unchanged since shown, a dated backup
/// first); Remove takes out only Luna's handlers, and the file only when Luna
/// made it. Codex runs them once the user trusts them in Codex's own review.
/// The folders are injectable: the test host only ever uses temp folders.
struct CodexHookInstaller {
    /// `$CODEX_HOME`, else `~/.codex`.
    var codexHome: URL
    /// Where the bridge is copied: Application Support/Luna/codex.
    var supportDir: URL
    /// The bridge as the app bundles it.
    var bundledScript: URL?
    var defaults: UserDefaults?

    static let createdKey = "codex.hooksFileCreated"

    var hooksFile: URL { codexHome.appendingPathComponent("hooks.json") }
    var script: URL { supportDir.appendingPathComponent("codex").appendingPathComponent(CodexHooks.scriptName) }
    var command: String { CodexHooks.command(script: script) }

    /// This Mac's, or nil in the test host: nothing real is read or written there.
    static var live: CodexHookInstaller? {
        guard !HookServer.isTestHost else { return nil }
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return CodexHookInstaller(codexHome: env ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
                                  supportDir: HookServer.supportDir,
                                  bundledScript: Bundle.main.url(forResource: "luna-codex-hook", withExtension: "js", subdirectory: "CodexHook"),
                                  defaults: .standard)
    }

    private func read(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    /// Codex has a home on this Mac (it has run at least once).
    var codexFound: Bool { FileManager.default.fileExists(atPath: codexHome.path) }

    var installed: Bool { CodexHooks.installed(read(hooksFile), command: command) }

    /// Luna has handlers there, whatever their command.
    var hasOwn: Bool { read(hooksFile).flatMap(CodexHooks.uninstall) != nil }

    /// Install, to show first.
    func installEdit() throws -> ConfigEdit {
        let current = read(hooksFile)
        return ConfigEdit(file: hooksFile, original: current, edited: try CodexHooks.install(current, command: command))
    }

    /// The click on Install: the bridge copied, then the edit applied as shown.
    func install(_ edit: ConfigEdit, now: Date = Date()) throws {
        guard let bundledScript else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: script.path) { try fm.removeItem(at: script) }
        try fm.copyItem(at: bundledScript, to: script)
        try edit.apply(now: now)
        if edit.original == nil { defaults?.set(true, forKey: Self.createdKey) }
    }

    /// Remove, to show first; nil when Luna has nothing there.
    func removalEdit() -> ConfigEdit? {
        guard let current = read(hooksFile) else { return nil }
        return CodexHooks.removal(file: hooksFile, current: current, created: defaults?.bool(forKey: Self.createdKey) ?? false)
    }

    /// The click on Remove: the edit applied as shown, then the bridge deleted.
    func remove(_ edit: ConfigEdit, now: Date = Date()) throws {
        try edit.apply(now: now)
        if edit.edited == nil { defaults?.removeObject(forKey: Self.createdKey) }
        try? FileManager.default.removeItem(at: script)
    }
}
