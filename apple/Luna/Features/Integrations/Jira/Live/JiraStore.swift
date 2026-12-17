import Foundation
import LunaMachine
import Observation

/// Jira for the rest of Luna, as the Luna machine has it: the issues assigned
/// to you and what you finished this week, each site's facts, each project's
/// Jira settings. The machine reads Jira, holds its tokens and writes to it
/// (`MachineJiraDomain`); this is only what it told last, for every reader of
/// Luna's: the window, the inspector, mentions, the composer, session tools.
/// Luna reads and writes nothing of Jira itself, so there is no loop, no
/// token and no copy of an issue kept here.
@MainActor
@Observable
final class JiraStore {
    static let shared = JiraStore()

    /// What the machine's last read says.
    enum State: Equatable, Sendable {
        /// The machine has no Jira site.
        case notSetUp
        case checking
        case connected
        case failed(String)
    }

    private(set) var state: State = .checking
    /// Your open issues.
    private(set) var assigned: [JiraIssue] = []
    /// What you finished in the last seven days.
    private(set) var doneThisWeek: [JiraIssue] = []
    /// When the machine last read them.
    private(set) var lastRead: Date?
    /// The machine is reading now.
    private(set) var reading = false
    /// Everything the machine's last read held; nil before it said anything.
    private(set) var machineReads: JiraMachineReads?
    /// What asks the machine: its domain.
    @ObservationIgnored var machine: (any JiraMachine)?
    /// A machine is set up at all: with none, Jira shows "Connect a Harness".
    @ObservationIgnored var hasMachine: () -> Bool = { MachinePanes.groupState != .hidden }

    init() {}

    /// Hooks the store to the machine's Jira domain, once, at launch. The App Store build has none.
    #if !APPSTORE
    func start(connection: MachineConnection = .shared) {
        guard !HookServer.isTestHost else { return }
        let domain = connection.domains.jira
        machine = domain
        domain.onReads = { [weak self] in self?.take($0) }
        domain.onForget = { [weak self] in
            self?.forget()
            let desk = MachineCredentials.jira
            if desk.isRead || desk.isLoading || desk.isAdding || !desk.work.isEmpty { desk.forget() }
            MachineJira.mapping.forget()
        }
        domain.onSettings = {
            // Only what a pane has shown: nothing is asked until one does.
            Task {
                if MachineCredentials.jira.isRead { await MachineCredentials.jira.load() }
                if MachineJira.mapping.isRead { await MachineJira.mapping.load() }
            }
        }
    }
    #else
    func start() {}
    #endif

    // MARK: - What the machine has

    /// Jira has a site on the machine, or has not been asked yet.
    var isSetUp: Bool { machineReads?.state != .notSetUp }

    /// A site exists to read from.
    var canRead: Bool { machineReads?.sites.isEmpty == false }

    /// What the machine read, taken in; every reader sees only what changed.
    func take(_ reads: JiraMachineReads) {
        if machineReads != reads { machineReads = reads }
        if assigned != reads.assigned { assigned = reads.assigned }
        if doneThisWeek != reads.doneThisWeek { doneThisWeek = reads.doneThisWeek }
        if lastRead != reads.readAt { lastRead = reads.readAt }
        if reading != reads.isReading { reading = reads.isReading }
        if state != reads.state { state = reads.state }
    }

    /// The machine is another one, or is gone: what it said goes.
    func forget() {
        machineReads = nil
        assigned = []
        doneThisWeek = []
        lastRead = nil
        reading = false
        state = .checking
    }

    /// Read again, now.
    func pollNow() async { await machine?.refresh() }

    // MARK: - Projects

    /// The project's Jira as the machine has it; the default pattern while it has none.
    func settings(for project: UUID) -> JiraProjectSettings { machineReads?.projects[project] ?? JiraProjectSettings() }

    /// The board project set up for a Jira project key (on a site, when told).
    func project(forJiraKey key: String, site: String? = nil) -> UUID? {
        (machineReads?.projects ?? [:]).first { $0.value.projectKey == key && (site == nil || $0.value.site == site) }?.key
    }

    var projectKeys: Set<String> {
        Set((machineReads?.projects ?? [:]).values.map(\.projectKey).filter { !$0.isEmpty })
    }

    /// An issue read, by its id; a key alone names one only when a single site has it.
    func issue(_ key: String) -> JiraIssue? {
        if let issue = assigned.first(where: { $0.id == key }) ?? doneThisWeek.first(where: { $0.id == key }) { return issue }
        let named = (assigned + doneThisWeek).filter { $0.key == key }
        return Set(named.map(\.id)).count == 1 ? named[0] : nil
    }

    #if DEBUG
    /// Tests and snapshots: the store as if the machine had said `reads`.
    func preview(_ reads: JiraMachineReads?, machine: (any JiraMachine)? = nil) {
        self.machine = machine
        hasMachine = { reads != nil }
        if let reads { take(reads) } else { forget() }
    }
    #endif
}

enum JiraWords {
    static let warnDays = 14

    /// "read 3 m ago", or "not read yet".
    static func readAgo(_ last: Date?, now: Date) -> String {
        guard let last else { return "not read yet" }
        let seconds = max(0, Int(now.timeIntervalSince(last)))
        for (unit, letter) in [(86_400, "d"), (3_600, "h"), (60, "m")] where seconds >= unit {
            return "read \(seconds / unit) \(letter) ago"
        }
        return "read just now"
    }

    /// Whole days from today to the token's last day; negative once it is over.
    static func daysLeft(_ expires: Date, now: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expires)).day ?? 0
    }

    /// "The API token expires in 11 days"; nil while there is time.
    static func expiryWarning(_ expires: Date?, now: Date, calendar: Calendar = .current) -> String? {
        guard let expires else { return nil }
        let days = daysLeft(expires, now: now, calendar: calendar)
        switch days {
        case ..<0: return "The API token has expired"
        case 0: return "The API token expires today"
        case 1: return "The API token expires tomorrow"
        case ...warnDays: return "The API token expires in \(days) days"
        default: return nil
        }
    }
}
