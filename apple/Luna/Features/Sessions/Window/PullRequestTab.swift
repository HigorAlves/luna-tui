import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The inspector's PR tab, there only while the session's pull request is
/// open, draft or not: its branches, its checks, the threads still open and
/// what blocks it. "Fix the check" and "Answer threads" put the job in the
/// composer, to go when the user presses ↩; Ready for review asks first.
struct PullRequestTab: View {
    let pr: SessionPullRequest
    let session: AgentSession
    /// The session opened or linked it; else it is its branch's, and says so.
    var own = true
    /// Puts text in the composer; nothing is sent.
    let onDraft: (String) -> Void
    let onRefresh: () -> Void
    @State private var confirmingReady = false
    @State private var marking = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                header
                checks
                threads
                if !pr.blockers.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 14))
                            .foregroundStyle(InspectorInk.removed)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Blocked").font(.system(size: 12.5, weight: .semibold))
                            Text(Self.blockedReason(pr)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .inspectorCard()
                }
                actions
                if pr.isDraft { draft }
                if let failure { Text(failure).font(.system(size: 11)).foregroundStyle(InspectorInk.removed) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .confirmationDialog("Mark PR #\(pr.number) ready for review?", isPresented: $confirmingReady) {
            Button("Ready for review") { markReady() }
        } message: {
            Text("GitHub will ask its reviewers. This goes to GitHub now" + (ComposerGit.opensAs(session.cwd).map { ", as \($0)." } ?? "."))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                InspectorPill(text: pr.isDraft ? "Draft" : "Open", symbol: "arrow.triangle.branch",
                              fill: pr.isDraft ? Color.primary.opacity(0.06) : InspectorInk.state(.finished).opacity(0.15),
                              ink: pr.isDraft ? Color.secondary : InspectorInk.added,
                              size: 11, weight: .semibold, vertical: 2.5, horizontal: 8, radius: 10)
                if !own {
                    InspectorPill(text: "On this branch", fill: Color.primary.opacity(0.06), ink: .secondary,
                                  size: 11, weight: .medium, vertical: 2.5, horizontal: 8, radius: 10)
                        .help("Another session or you opened it; this session works on the branch it is for.")
                }
                HStack(spacing: 4) {
                    Text(pr.head).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "arrow.right").font(.system(size: 9))
                    Text(pr.base).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { onRefresh() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 11)) }
                    .buttonStyle(.borderless).help("Read the pull request again")
            }
            Text(pr.title).font(.system(size: 14.5, weight: .semibold)).lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Button { NSWorkspace.shared.open(pr.url) } label: {
                HStack(spacing: 3) {
                    Text("Open on GitHub")
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    @ViewBuilder private var checks: some View {
        if !pr.checks.isEmpty {
            let failed = !pr.failing.isEmpty
            let running = pr.checks.contains { $0.state == .running }
            let tone: BotState = failed ? .error : running ? .working : .finished
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: failed ? "xmark" : running ? "ellipsis" : "checkmark")
                        .font(.system(size: 8.5, weight: .bold)).foregroundStyle(InspectorInk.ink(tone))
                        .frame(width: 18, height: 18)
                        .background(InspectorInk.state(tone).opacity(0.18), in: Circle())
                    Text(Self.checksTitle(pr)).font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 4)
                    Text(Self.checksDetail(pr)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(pr.checks.filter { $0.state == .failed || $0.state == .running }) { c in
                        HStack(spacing: 6) {
                            Image(systemName: c.state == .failed ? "xmark" : "circle.dotted").font(.system(size: 9.5, weight: .bold))
                            Text(c.name).lineLimit(1)
                            Spacer(minLength: 4)
                            if let url = c.url {
                                Button("Log") { NSWorkspace.shared.open(url) }.buttonStyle(.plain)
                                    .font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                            }
                        }
                        .foregroundStyle(c.state == .failed ? InspectorInk.removed : InspectorInk.working)
                    }
                    let passed = pr.checks.filter { $0.state == .passed }
                    if !passed.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(InspectorInk.added)
                            Text(passed.map(\.name).joined(separator: " · ")).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 11.5))
                .padding(.leading, 26)
            }
            .inspectorCard()
        }
    }

    @ViewBuilder private var threads: some View {
        if !pr.threads.isEmpty || pr.review != .none {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "text.bubble").font(.system(size: 13))
                        .foregroundStyle(pr.review == .changesRequested ? InspectorInk.state(.approval)
                                         : pr.review == .approved ? InspectorInk.state(.finished) : Color.secondary)
                    Text(Self.reviewTitle(pr)).font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 4)
                    if !pr.threads.isEmpty {
                        Text("\(pr.threads.count) unresolved").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                ForEach(pr.threads) { t in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(Self.initials(t.author)).font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 16, height: 16).background(Color(hex: "#5B8DEF"), in: Circle())
                            Text("\(t.author) ·").foregroundStyle(.secondary)
                            Text(t.place).font(.system(size: 11, design: .monospaced)).foregroundStyle(SettingsTheme.accent)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 11))
                        Text(t.body).font(.system(size: 12)).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .inspectorCard()
        }
    }

    @ViewBuilder private var actions: some View {
        if !pr.failing.isEmpty || !pr.threads.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ask this session").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 2).padding(.top, 4)
                HStack(spacing: 6) {
                    if !pr.failing.isEmpty {
                        Button { onDraft(SessionPullRequest.fixChecksJob(pr)) } label: {
                            Label("Fix the check", systemImage: "hammer")
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 28, fullWidth: true))
                    }
                    if !pr.threads.isEmpty {
                        Button { onDraft(SessionPullRequest.answerThreadsJob(pr)) } label: {
                            Label("Answer \(pr.threads.count) thread\(pr.threads.count == 1 ? "" : "s")", systemImage: "text.bubble")
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 28, fullWidth: true))
                    }
                }
                Text("Puts the job in the composer; it goes when you press Return, into this session, which already knows the change.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }

    /// A draft waits on the user: Ready for review, asked first.
    private var draft: some View {
        let busy = session.status == .working
        return HStack(spacing: 8) {
            InspectorPill(text: "Draft", fill: Color.primary.opacity(0.06), ink: .secondary, size: 11, weight: .semibold,
                          vertical: 2.5, horizontal: 8, radius: 10)
            Text("Reviewers are asked once it's ready").font(.system(size: 11.5)).foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(marking ? "Marking…" : "Ready for review…") { confirmingReady = true }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                .disabled(busy || marking)
                .help(busy ? "Waits until the agent is done" : "Asks first, then tells GitHub")
        }
        .inspectorCard()
    }

    private func markReady() {
        marking = true; failure = nil
        Task {
            do { try await SessionPullRequest.markReady(pr, folder: session.cwd); onRefresh() }
            catch { failure = error.localizedDescription }
            marking = false
        }
    }

    /// "1 check failed · 6 of 7 passed", "All 7 checks passed", "3 running".
    nonisolated static func checksLine(_ pr: SessionPullRequest) -> String {
        let total = pr.checks.count, failed = pr.failing.count
        let running = pr.checks.filter { $0.state == .running }.count
        if failed > 0 { return "\(failed) check\(failed == 1 ? "" : "s") failed · \(pr.passed) of \(total) passed" }
        if running > 0 { return "\(running) running · \(pr.passed) of \(total) passed" }
        return "All \(total) check\(total == 1 ? "" : "s") passed"
    }

    /// The checks card's title: "1 check failed", "2 running", "All 7 checks passed".
    nonisolated static func checksTitle(_ pr: SessionPullRequest) -> String {
        let total = pr.checks.count, failed = pr.failing.count
        let running = pr.checks.filter { $0.state == .running }.count
        if failed > 0 { return "\(failed) check\(failed == 1 ? "" : "s") failed" }
        if running > 0 { return "\(running) running" }
        return "All \(total) check\(total == 1 ? "" : "s") passed"
    }

    /// Beside it: "6 of 7 passed"; nothing once all have.
    nonisolated static func checksDetail(_ pr: SessionPullRequest) -> String {
        pr.passed == pr.checks.count ? "" : "\(pr.passed) of \(pr.checks.count) passed"
    }

    /// The threads card's title: "Changes requested", "Approved".
    nonisolated static func reviewTitle(_ pr: SessionPullRequest) -> String {
        switch pr.review {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .required: "Review needed"
        case .none: "Open threads"
        }
    }

    /// "GitHub: changes requested, a check is red".
    nonisolated static func blockedReason(_ pr: SessionPullRequest) -> String {
        "GitHub: " + pr.blockers.joined(separator: ", ")
    }

    /// "jrocha" → "JR": the avatar's letters.
    nonisolated static func initials(_ author: String) -> String { GitHubLogin.initials(author) }

    /// "Changes requested · 2 unresolved", "Approved", "Review needed".
    nonisolated static func reviewLine(_ pr: SessionPullRequest) -> String {
        let review = switch pr.review {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .required: "Review needed"
        case .none: "No review yet"
        }
        return pr.threads.isEmpty ? review : "\(review) · \(pr.threads.count) unresolved"
    }
}
