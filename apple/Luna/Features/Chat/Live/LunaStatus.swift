import Foundation
import FoundationModels
import BuddyEngine

/// Luna's own data, as the chat's `lunaStatus` tool says it: the sessions
/// waiting on the user, the next event, the focus, pull requests, deploys
/// and desks. Taken from what the island already shows, so the tool reads
/// nothing new and asks no service.
struct LunaStatus: Equatable, Sendable {

    /// What the model may ask about.
    @Generable
    enum Topic: String, CaseIterable, Sendable {
        case sessions, calendar, focus, pullRequests, deploys, desks, everything
    }

    /// A Claude Code session waiting on the user.
    struct Waiting: Equatable, Sendable {
        var project: String
        /// A question rather than an approval.
        var asking: Bool
    }

    /// A session at work, and what it is doing now: "Edit HookServer.swift".
    struct Working: Equatable, Sendable {
        var project: String
        var step: String
    }

    struct Event: Equatable, Sendable {
        var title: String
        var start: Date
        var end: Date
        var allDay = false
    }

    struct PullRequest: Equatable, Sendable {
        /// "luna#10".
        var name: String
        var title: String
        /// "checks failing", "ready to merge".
        var state: String
    }

    struct Deploy: Equatable, Sendable {
        var project: String
        /// Vercel's, in words: Ready, Error, Canceled.
        var status: String
        var at: Date
    }

    struct Desk: Equatable, Sendable {
        /// 1–9, the key that puts it back; 0 for none.
        var slot: Int
        var name: String
    }

    var waiting: [Waiting] = []
    var working: [Working] = []
    var nextEvent: Event?
    /// Seconds left in a running focus; nil with none running.
    var focusLeft: TimeInterval?
    var pullRequests: [PullRequest] = []
    var deploys: [Deploy] = []
    var desks: [Desk] = []

    static let nothing = "Nothing waiting."

    /// What the island shows now: sessions on approval or a question, the
    /// first event not yet over, a running focus, the user's first five pull
    /// requests, the last three deploys and the desks by key.
    @MainActor static func live(_ state: IslandState, engine: PomodoroEngine, desks: [DeskSummary], now: Date = .now) -> LunaStatus {
        var status = LunaStatus()
        status.waiting = state.tasks.compactMap { task in
            switch task.state {
            case .approval: Waiting(project: task.name, asking: false)
            case .question: Waiting(project: task.name, asking: true)
            default: nil
            }
        }
        status.working = state.tasks.compactMap { task in
            guard [.working, .thinking, .searching].contains(task.state) else { return nil }
            let step = task.steps.indices.contains(task.stepIndex) ? task.steps[task.stepIndex] : ""
            return Working(project: task.name, step: step)
        }
        status.nextEvent = state.calendarEvents.sorted { $0.startDate < $1.startDate }.first { $0.endDate >= now }
            .map { Event(title: $0.title, start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay) }
        status.focusLeft = engine.isRunning && engine.phase.isFocus ? engine.remaining : nil
        status.pullRequests = (state.githubSnapshot?.myPullRequests ?? []).prefix(5).map(PullRequest.init)
        // Vercel hidden in Labs: the chat has no deploys to tell (none are read either).
        status.deploys = !Integration.vercel.isShown() ? [] : state.vercelDeployments.prefix(3).map { Deploy(project: $0.projectName, status: $0.statusLabel, at: $0.createdAt) }
        status.desks = DeskService.ordered(desks).map { Desk(slot: $0.slot, name: $0.name) }
        return status
    }

    /// The topic in words; everything is each topic with something to say.
    func text(_ topic: Topic, now: Date) -> String {
        switch topic {
        case .sessions:     return sessions ?? Self.nothing
        case .calendar:     return calendar(now: now) ?? "Nothing on the calendar."
        case .focus:        return focus ?? "No focus running."
        case .pullRequests: return pulls ?? "No open pull requests."
        case .deploys:      return deployLines(now: now) ?? "No recent deploys."
        case .desks:        return deskLine ?? "No saved desks."
        case .everything:
            let said = [sessions, calendar(now: now), focus, pulls, deployLines(now: now), deskLine].compactMap { $0 }
            return said.isEmpty ? Self.nothing : said.joined(separator: " ")
        }
    }

    // MARK: - Each topic, nil with nothing to say

    private var sessions: String? {
        let asks = waiting.map { $0.asking ? "\($0.project) has a question." : "\($0.project) is waiting for your approval." }
        let works = working.map { $0.step.isEmpty ? "\($0.project) is working." : "\($0.project) is working: \($0.step)." }
        let said = asks + works
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    private func calendar(now: Date) -> String? {
        guard let event = nextEvent else { return nil }
        if event.allDay { return "Today: \(event.title), all day." }
        if event.start <= now { return "Now: \(event.title), until \(Self.time(event.end))." }
        return "Next: \(event.title) at \(Self.time(event.start)), in \(Self.span(event.start.timeIntervalSince(now)))."
    }

    private var focus: String? {
        focusLeft.map { "Focus: \(max(1, Int(($0 / 60).rounded()))) min left." }
    }

    private var pulls: String? {
        pullRequests.isEmpty ? nil : pullRequests.map { "\($0.name) \($0.title): \($0.state)." }.joined(separator: " ")
    }

    private func deployLines(now: Date) -> String? {
        guard !deploys.isEmpty else { return nil }
        return deploys.map { deploy in
            let ago = deploy.at.shortAgo(from: now, underAMinute: "")
            return "\(deploy.project): \(deploy.status), \(ago.isEmpty ? "just now" : "\(ago) ago")."
        }.joined(separator: " ")
    }

    private var deskLine: String? {
        desks.isEmpty ? nil : "Desks: " + desks.map { $0.slot > 0 ? "\($0.slot) \($0.name)" : $0.name }.joined(separator: ", ") + "."
    }

    /// "9:30 AM", the en_US way whatever the Mac's locale: every string Luna
    /// says is English.
    private static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    /// "8 minutes", "1 hour", "2 hours 5 minutes".
    private static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        func unit(_ n: Int, _ name: String) -> String { "\(n) \(name)\(n == 1 ? "" : "s")" }
        guard minutes >= 60 else { return unit(minutes, "minute") }
        let hours = unit(minutes / 60, "hour")
        return minutes % 60 == 0 ? hours : "\(hours) \(unit(minutes % 60, "minute"))"
    }
}

extension LunaStatus.PullRequest {
    /// The one thing worth saying about it: what stands between it and merging.
    init(_ pr: GitHubPullRequest) {
        let state: String
        let checks = GitChecks.of(pr).state
        if pr.isReadyToMerge { state = "ready to merge" }
        else if checks == .failure { state = "checks failing" }
        else if pr.review == .changesRequested { state = "changes requested" }
        else if pr.hasConflicts { state = "has conflicts" }
        else if checks == .pending { state = "checks running" }
        else if pr.isDraft { state = "draft" }
        else if pr.review == .required { state = "waiting for review" }
        else { state = "open" }
        self.init(name: pr.shortName, title: pr.title, state: state)
    }
}
