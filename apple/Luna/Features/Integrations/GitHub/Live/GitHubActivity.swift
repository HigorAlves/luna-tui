import Foundation
import Observation
import BuddyEngine

// MARK: - GitHubActivity
// Turns GitHub polls into the buddy speaking up: what changed since the last poll
// (a review request, checks going red or green, a PR ready to merge) and, every
// so often, a digest of what is waiting. The rules are pure and tested; the
// shared instance decides when to say them and how loudly.

@MainActor
@Observable
final class GitHubActivity {
    static let shared = GitHubActivity()

    @ObservationIgnored private let island: IslandState
    @ObservationIgnored private let pomodoro: PomodoroEngine
    @ObservationIgnored private let gitContext: SessionGitContext
    @ObservationIgnored private let focus: FocusSession
    @ObservationIgnored private let sounds: SoundEngine
    @ObservationIgnored private let scenes: SceneTriggers

    init(island: IslandState = .shared, pomodoro: PomodoroEngine = .shared, gitContext: SessionGitContext = .shared,
         focus: FocusSession = .shared, sounds: SoundEngine = .shared, scenes: SceneTriggers = .shared) {
        self.island = island
        self.pomodoro = pomodoro
        self.gitContext = gitContext
        self.focus = focus
        self.sounds = sounds
        self.scenes = scenes
    }

    enum Event: Equatable {
        case reviewRequested(GitHubPullRequest)
        case checksFailed(GitHubPullRequest)
        case checksPassed(GitHubPullRequest)
        case readyToMerge(GitHubPullRequest)
        case changesRequested(GitHubPullRequest)

        var pullRequest: GitHubPullRequest {
            switch self {
            case .reviewRequested(let pr), .checksFailed(let pr), .checksPassed(let pr),
                 .readyToMerge(let pr), .changesRequested(let pr): pr
            }
        }

        var message: String {
            let pr = pullRequest
            switch self {
            case .reviewRequested:  return "\(GitInbox.author(pr)) asked for your review on \(pr.shortName): \(pr.title)"
            case .checksFailed:     return "Checks failed on \(pr.shortName): \(pr.title)"
            case .checksPassed:     return "Checks are green again on \(pr.shortName)"
            case .readyToMerge:     return "\(pr.shortName) is ready to merge"
            case .changesRequested: return "Changes requested on \(pr.shortName): \(pr.title)"
            }
        }

        /// The Digest line's words: "#27 is ready to merge".
        var digestWords: String {
            let n = "#\(pullRequest.number)"
            switch self {
            case .reviewRequested:  return "review asked on \(n)"
            case .checksFailed:     return "checks failed on \(n)"
            case .checksPassed:     return "checks green on \(n)"
            case .readyToMerge:     return "\(n) is ready to merge"
            case .changesRequested: return "changes asked on \(n)"
            }
        }

        var sound: String {
            switch self {
            case .reviewRequested:  "question"
            case .checksFailed:     "error"
            case .checksPassed:     "finish"
            case .readyToMerge:     "proud"
            case .changesRequested: "question"
            }
        }

        func isEnabled(in settings: GitHubAlertSettings) -> Bool {
            switch self {
            case .reviewRequested:  settings.reviewRequests
            case .checksFailed:     settings.checksFailed
            case .checksPassed:     settings.checksFixed
            case .readyToMerge:     settings.readyToMerge
            case .changesRequested: settings.changesRequested
            }
        }
    }

    // MARK: Pure rules

    /// What changed between two polls. The first poll has nothing to compare
    /// with: it is summed up by the digest instead of one alert per open PR.
    nonisolated static func events(from old: GitHubSnapshot?, to new: GitHubSnapshot) -> [Event] {
        guard let old else { return [] }
        var events: [Event] = []

        // Git's Review requested: never your own PR, though your team is asked.
        let known = Set(old.reviewRequests.map(\.id))
        events += GitInbox.reviewRequested(new).map(\.pr).filter { !known.contains($0.id) }.map(Event.reviewRequested)

        let before = Dictionary(old.myPullRequests.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for pr in new.myPullRequests {
            guard let was = before[pr.id] else { continue }
            let now = GitChecks.of(pr).state, then = GitChecks.of(was).state
            if now == .failure && then != .failure {
                events.append(.checksFailed(pr))
            } else if now == .success && then == .failure && !pr.isReadyToMerge {
                events.append(.checksPassed(pr))
            }
            if pr.isReadyToMerge && !was.isReadyToMerge {
                events.append(.readyToMerge(pr))
            }
            if pr.review == .changesRequested && was.review != .changesRequested {
                events.append(.changesRequested(pr))
            }
        }
        return events
    }

    /// One line of what is waiting on the user; nil when nothing is.
    nonisolated static func digest(_ s: GitHubSnapshot) -> String? {
        var parts: [String] = []
        let reviews = GitInbox.reviewRequested(s).count
        if reviews > 0 {
            parts.append(reviews == 1 ? "1 PR is waiting for your review" : "\(reviews) PRs are waiting for your review")
        }
        let failing = s.failing.count
        if failing > 0 {
            parts.append(failing == 1 ? "1 of your PRs has failing checks" : "\(failing) of your PRs have failing checks")
        }
        let ready = s.readyToMerge.count
        if ready > 0 {
            parts.append(ready == 1 ? "1 is ready to merge" : "\(ready) are ready to merge")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    nonisolated static func isDigestDue(now: Date, lastSaid: Date?, every interval: TimeInterval, focusing: Bool) -> Bool {
        guard interval > 0, !focusing else { return false }
        guard let lastSaid else { return true }
        return now.timeIntervalSince(lastSaid) >= interval
    }

    /// `owner/name` of a GitHub remote, https or ssh; nil for anything else.
    nonisolated static func repository(fromRemote remote: String) -> String? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.firstMatch(of: /github\.com[:\/]([^\/\s]+)\/([^\/\s]+?)(?:\.git)?\/?$/) else { return nil }
        return "\(match.1)/\(match.2)"
    }

    /// The user's open PR for a session's repository and branch.
    nonisolated static func pullRequest(in s: GitHubSnapshot, repository: String, branch: String) -> GitHubPullRequest? {
        s.myPullRequests.first {
            $0.repository.caseInsensitiveCompare(repository) == .orderedSame && $0.branch == branch
        }
    }

    /// What "Ask Claude to fix" sends to the session working on the PR.
    nonisolated static func fixChecksPrompt(for pr: GitHubPullRequest) -> String {
        GitInbox.fixChecksJob(pr) + " Then push."
    }

    // MARK: Speaking up

    private var lastDigestAt: Date?
    /// A message held back during a focus session or while the user was busy,
    /// said at the next chance.
    private var deferred: String?

    /// A new snapshot: stored for every reader, then, with `announce`, what
    /// changed since the last one said. The Luna machine works out what changed
    /// itself and sends it apart (`announce(_:)`), so its snapshots come with
    /// `announce: false`.
    func receive(_ snapshot: GitHubSnapshot, announce: Bool = true, readAt: Date? = nil) {
        let state = island
        let previous = state.githubSnapshot
        // Most polls change nothing; only a different snapshot notifies its observers.
        if previous != snapshot { state.githubSnapshot = snapshot }
        // When GitHub was read: the machine's own poll, which may be older than this hearing of it.
        state.githubUpdatedAt = readAt ?? Date()
        gitContext.refreshPullRequests(from: snapshot)
        HookServer.writeLog("GitHub @\(snapshot.login): \(snapshot.reviewRequestCount) reviews waiting, "
            + "\(snapshot.myPullRequestCount) open PRs, \(snapshot.failing.count) failing")
        if announce { self.announce(Self.events(from: previous, to: snapshot)) }
    }

    /// What changed, said under the usual rules: noted for Home's Digest,
    /// the ones switched on said (or held), else the digest when it's due.
    func announce(_ moved: [Event]) {
        let state = island
        let settings = state.githubAlerts
        // Home's Digest line hears every one, said or not.
        for e in moved { state.digest.note(.pullRequest(e.digestWords)) }
        // Once the machine works out the inbox, its pull requests are said from its notices.
        guard ChatSay.saysOwn(byMachine: true) else { deferred = nil; return }
        let events = moved.filter { $0.isEnabled(in: settings) }
        if let first = events.first {
            let message = events.count == 1
                ? first.message
                : first.message + " — and \(events.count - 1) more"
            say(message, sound: first.sound)
            lastDigestAt = Date()   // an alert counts as being told
        } else if let snapshot = state.githubSnapshot, let digest = Self.digest(snapshot),
                  Self.isDigestDue(now: Date(), lastSaid: lastDigestAt,
                                   every: settings.digestEvery, focusing: isFocusing) {
            say(digest, sound: "blip")
            lastDigestAt = Date()
        } else if let held = deferred, canInterrupt {
            deferred = nil
            say(held, sound: "blip")
        }
    }

    private var isFocusing: Bool {
        pomodoro.isRunning && pomodoro.phase.isFocus
    }

    /// Not over an approval or a question, not while the user is using the
    /// island for something else, not during focus.
    private var canInterrupt: Bool {
        let state = island
        let busyElsewhere = state.mode == .expanded && state.view != .inbox
        return !isFocusing && !state.isPinned && state.pendingApproval == nil
            && state.pendingQuestion == nil && !busyElsewhere
    }

    private func say(_ message: String, sound: String) {
        let state = island
        state.githubAnnouncement = message
        HookServer.writeLog("GitHub: buddy \(canInterrupt ? "says" : "holds") \"\(message)\"")
        guard canInterrupt else {
            // Held for later; the Inbox shows it when opened. A focus counts it.
            focus.heldMessage(id: "github:\(message.hashValue)", source: "GitHub")
            if deferred == nil { state.digest.note(.held) }
            deferred = message
            return
        }
        sounds.play(sound)
        // With event scenes on, the buddy brings it out on a placard.
        let waiting = state.githubSnapshot.map { GitInbox.reviewRequested($0).count } ?? 0
        if scenes.github(message, count: waiting > 0 ? waiting : nil) { return }
        state.buddy.emote(.wink, silent: true)
        NotificationCenter.default.post(name: .hookExpand, object: IslandView.inbox)
    }
}
