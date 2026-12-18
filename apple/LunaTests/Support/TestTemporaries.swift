import Foundation

/// What a suite makes outside itself, taken away with it.
final class TestTemporaries: @unchecked Sendable {
    private let lock = NSLock()
    private var folders: [URL] = []

    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "luna-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        lock.withLock { folders.append(url) }
        return url
    }

    /// Defaults held in memory: a suite's domain, written and removed, still leaves its file in ~/Library/Preferences.
    func defaults() -> UserDefaults { MemoryDefaults() }

    /// A folder that passes for luna's, unless told otherwise.
    func machineFolder(makefile: String? = "up: ## Start\n\t@pnpm start\ndown:\n\t@pnpm stop\n", machine: Bool = true, named: String = "luna") throws -> URL {
        let url = try folder().appending(path: named, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url.appending(path: machine ? "apps/machine" : "apps"), withIntermediateDirectories: true)
        if let makefile { try makefile.write(to: url.appending(path: "Makefile"), atomically: true, encoding: .utf8) }
        return url
    }

    deinit {
        for url in folders { try? FileManager.default.removeItem(at: url) }
    }
}

/// Defaults that reach no domain: what is set is this object's alone.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    // A name of its own, so that nothing asked past the overrides below is anyone's.
    init() { super.init(suiteName: "dev.higoralves.Luna.tests.memory")! }
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
}
