import Foundation
import LunaMachine

// MARK: - JiraMachine
// Jira as the Luna machine has it: several sites, each read by itself there,
// its tokens there. What `JiraStore` shows, and what the window, the composer
// and the Import sheet ask of it. Every write is a person's click, names its site and carries
// its own key; nothing is queued while the machine can't be reached.

/// A Jira site the machine has, as it answered last.
struct JiraSiteFacts: Identifiable, Equatable, Sendable {
    /// Its address: "acme.atlassian.net".
    var site: String
    /// The credential's id on the machine.
    var credential: String?
    var account: JiraAccount?
    var tokenExpires: Date?
    var readAt: Date?
    /// Why it can't be read, in the machine's words.
    var problem: String?
    /// Its token was refused or is over: a new one is the way out.
    var isRefused = false
    var id: String { site }

    var zone: TimeZone? { account?.timeZone.flatMap(TimeZone.init(identifier:)) }
}

/// What the machine's Jira came to, for every reader of Luna's.
struct JiraMachineReads: Equatable, Sendable {
    var sites: [JiraSiteFacts] = []
    var assigned: [JiraIssue] = []
    var doneThisWeek: [JiraIssue] = []
    var intake: [JiraIssue] = []
    /// Each planner project's Jira as it is in force, by the project's id.
    var projects: [UUID: JiraProjectSettings] = [:]
    var state = JiraStore.State.checking
    var readAt: Date?
    var isReading = false

    func site(_ name: String?) -> JiraSiteFacts? { name.flatMap { n in sites.first { $0.site == n } } }
    /// Whether issues must say their site: only where two meet.
    var mixes: Bool { sites.count > 1 }
}

/// What came of an import.
struct JiraImported: Equatable, Sendable {
    var ticket: UUID
    /// False: an open ticket already held the issue; nothing of the sheet's was sent.
    var created: Bool
    /// "LUNA-52", once the machine numbered it.
    var name: String?
    var column: String?
    /// It was asked to start and did.
    var started = false
    /// The ticket is there, and what was asked after it didn't go: in the machine's words.
    var problem: String?
}

@MainActor
protocol JiraMachine: AnyObject {
    /// Why nothing can be sent now, in a sentence; nil when it can.
    var offline: String? { get }
    func refresh() async
    /// Read whole, its comments too.
    func issue(_ ref: JiraRef) async throws -> JiraIssue
    /// A key or words, on every site unless one is named.
    func search(_ text: String, site: String?) async throws -> [JiraIssue]
    func transitions(_ ref: JiraRef) async throws -> [MachineJiraTransition]
    /// The issue after the move.
    func move(_ ref: JiraRef, transition: String, fields: [String: String], key: String) async throws -> JiraIssue
    func comment(_ markdown: String, on ref: JiraRef, key: String) async throws
    func issueTypes(site: String, project: String) async throws -> [String]
    func create(_ issue: MachineJiraNewIssue, key: String) async throws -> JiraIssue
    func link(_ ref: JiraRef, ticket: UUID) async throws
    func unlink(ticket: UUID) async throws
    func importIssue(_ ref: JiraRef, edit: JiraImportEdit, start: Bool, key: String) async throws -> JiraImported
    /// The edits again, and the start, on a ticket an import already made.
    func finish(_ made: JiraImported, edit: JiraImportEdit, start: Bool) async -> JiraImported
}

/// Why nothing was sent, for a person.
struct JiraMachineRefusal: LocalizedError, Equatable {
    let words: String
    var errorDescription: String? { words }
}

/// A request's own name, the same while what it sends is the same: a retry of
/// one that may have gone never sends it twice.
struct JiraSendKey: Equatable {
    private var sent: String?
    private(set) var key = UUID().uuidString.lowercased()

    /// The key for `body`, a new one once the body changed.
    mutating func of(_ body: String) -> String {
        if let sent, sent != body { key = UUID().uuidString.lowercased() }
        sent = body
        return key
    }

    /// The person looked, and sends it again: another request.
    mutating func again() {
        sent = nil
        key = UUID().uuidString.lowercased()
    }
}

/// The words Jira is said in while it is the machine's.
enum JiraMachineWords {
    static let unreachable = "The Harness can't be reached."

    /// A site as its tag says it: "acme"; whole when two begin alike.
    static func tag(_ site: String, among sites: [String]) -> String {
        let short: (String) -> String = { String($0.split(separator: ".").first ?? "") }
        let mine = short(site)
        guard !mine.isEmpty, sites.filter({ short($0) == mine }).count <= 1 else { return site }
        return mine
    }

    /// Why a comment can't be posted: no machine, the machine's own reason, else the issue's; nil when it can.
    @MainActor static func commentOff(machine: (any JiraMachine)?, issue: String?) -> String? {
        guard let machine else { return off(unreachable) }
        return (machine.offline ?? issue).map(off)
    }

    /// "Off: the Harness can't be reached", under what can't be pressed.
    static func off(_ reason: String) -> String {
        let r = reason.hasSuffix(".") ? String(reason.dropLast()) : reason
        return "Off: " + (r.first.map { $0.lowercased() } ?? "") + r.dropFirst()
    }

    static func words(_ error: Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }

    /// It may have been sent, and nobody knows: a person looks before it is sent again.
    static func mayHaveGone(_ error: Error) -> Bool {
        guard let error = error as? MachineError else { return false }
        return error.refusal == .idempotencyPending
    }
}
