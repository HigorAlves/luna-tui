import Foundation
import LunaRuntime

/// The next turn's `claude` process, started once a turn ends so a
/// follow-up skips the CLI's own startup (PandaCode's `warm.rs`). A spare
/// writes nothing and waits on stdin; it is adopted only when its command
/// line still matches and no launch came in between, else it is ended and
/// the turn starts cold. Two are kept at most, each ten minutes at most, unless
/// Settings → Sessions says fewer or shorter (`SessionsSettings`).
final class ClaudeWarmPool: @unchecked Sendable {
    struct Spare {
        /// Everything that shapes the launch but the MCP server's address.
        let key: String
        /// The session's transport.
        let owner: ObjectIdentifier
        /// The session's launch count when the spare was made.
        let epoch: Int
        let process: LineProcess
        /// Luna's tools for the turn it will run.
        let host: LunaMCPHost?
        var born = ContinuousClock.now
    }

    static let shared = ClaudeWarmPool()

    /// Settings → Sessions → "Start the next turn early": on unless turned off.
    static let settingKey = "agents.warmSpares"
    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: settingKey) as? Bool ?? true
    }

    /// Turned off: every spare goes now.
    func dropAll() {
        let all = lock.withLock { () -> [Spare] in defer { spares = [] }; return spares }
        all.forEach(Self.end)
    }
    /// Each spare is an idle CLI process: only the most recent sessions keep one.
    static var limit: Int { SessionsSettings.warmLimit() }

    /// Fixed for a test; nil reads Settings each time a spare is made or taken.
    private let fixedIdle: Duration?
    private var idle: Duration { fixedIdle ?? SessionsSettings.warmIdle() }
    private let lock = NSLock()
    private var spares: [Spare] = []

    init(idle: Duration? = nil) { self.fixedIdle = idle }

    var count: Int { lock.withLock { spares.count } }

    func put(_ spare: Spare) {
        let limit = Self.limit
        let ended = lock.withLock { () -> [Spare] in
            var out = spares.filter { $0.owner == spare.owner }
            spares.removeAll { $0.owner == spare.owner }
            spares.append(spare)
            while spares.count > limit { out.append(spares.removeFirst()) }
            return out
        }
        ended.forEach(Self.end)
        // Its one timer: nobody came for it.
        let born = spare.born, process = spare.process, idle = self.idle
        Task.detached { [weak self] in
            try? await Task.sleep(for: idle)
            guard let self else { return }
            let late = self.lock.withLock { () -> Spare? in
                guard let i = self.spares.firstIndex(where: { $0.process === process && $0.born == born }) else { return nil }
                return self.spares.remove(at: i)
            }
            late.map(Self.end)
        }
    }

    /// The owner's spare when it still fits; any other it had is ended.
    func take(owner: ObjectIdentifier, key: String, epoch: Int) -> Spare? {
        guard let spare = lock.withLock({ () -> Spare? in
            guard let i = spares.firstIndex(where: { $0.owner == owner }) else { return nil }
            return spares.remove(at: i)
        }) else { return nil }
        guard spare.key == key, spare.epoch == epoch, spare.process.isRunning, ContinuousClock.now - spare.born < idle else {
            Self.end(spare)
            return nil
        }
        return spare
    }

    /// The session closed: its spare goes with it.
    func drop(owner: ObjectIdentifier) {
        let mine = lock.withLock { () -> [Spare] in
            let out = spares.filter { $0.owner == owner }
            spares.removeAll { $0.owner == owner }
            return out
        }
        mine.forEach(Self.end)
    }

    private static func end(_ spare: Spare) {
        spare.process.stop()
        spare.host?.stop()
    }
}
