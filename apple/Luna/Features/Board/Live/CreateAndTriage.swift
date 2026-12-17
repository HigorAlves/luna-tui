import Foundation

/// Create and triage (New task) and Import and triage (Jira's Import): the
/// ticket is made in Intake as any other, then, from that click only, started:
/// the machine's Triage is Start's first stage, the same as a drop on Triage.
@MainActor
enum CreateAndTriage {
    /// The button's help, New task's and Import's.
    nonisolated static let help = "The Harness starts it, and triages it first: your click"

    /// Why the ticket can't be triaged from the sheet, or nil when it can: the machine needs its project's repository,
    /// and the App Store build starts nothing.
    nonisolated static func blocker(project id: UUID?, board: Board) -> String? {
        if isAppStore { return "Starting an agent needs Luna's direct build." }
        return id.flatMap(board.project) == nil ? "Pick a project first: the Harness needs its repository." : nil
    }

    /// The help a disabled button shows: what it does, and why not now.
    nonisolated static func help(blocker: String?) -> String {
        blocker.map { "\(help). \($0)" } ?? help
    }

    nonisolated static var isAppStore: Bool {
        #if APPSTORE
        true
        #else
        false
        #endif
    }

    /// After the ticket is made in Intake: Start, the machine's. True when it was asked.
    @discardableResult
    static func triage(_ id: UUID, store: BoardStore) -> Bool {
        store.start(id)
    }
}
