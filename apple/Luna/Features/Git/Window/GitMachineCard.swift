#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI

/// The Luna machine's task on the picked pull request, in the inspector: what
/// it does and what it has spent; at a review's gate, the verdict, body, line
/// comments and thread replies it would post; stopped, why, with Retry and Stop.
/// Post review answers the gate that was shown (the machine posts exactly that,
/// approve or request changes included, and refuses a gate that moved on); Send
/// back has it review again with your note. Nothing is sent but from these buttons.
struct GitMachineCard: View {
    let pull: GitPull
    @Environment(MachineConnection.self) private var machine
    @Environment(GitDesk.self) private var desk
    @State private var working = false
    @State private var failure: String?
    @State private var sendingBack = false
    @State private var note = ""
    @State private var showComments = false
    /// The review asked to be posted, as it was shown: waiting on the confirmation.
    @State private var confirming: (task: MachineTask, prompt: KeyPrompt.ID)?
    /// The failed post asked to be retried, waiting on its sheet.
    @State private var reposting: Repost?

    /// What retrying a failed post would send, as read when it was asked.
    struct Repost: Identifiable {
        let task: MachineTask
        /// Nil when the approved review couldn't be read.
        let review: ReviewDraft?
        var id: String { task.id }
    }

    private var connection: MachineGitHubDomain { machine.github }

    private static let changed = "The draft changed on the Harness. Read it again before posting."

    var body: some View {
        if let job = pull.pr.machine?.job {
            let task = connection.tasks[job.id]
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: job.isWatching ? "eye" : job.action.symbol).font(.system(size: 12.5))
                        .foregroundStyle(SettingsTheme.accent).frame(width: 14)
                    Text(Self.title(job, review: task?.gate?.review, waiting: task?.waitingOnYou ?? false))
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 4)
                    Text(Self.facts(task)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let task, task.isStuck {
                    stuck(task)
                } else if let task, task.waitingOnYou, let review = task.gate?.review {
                    reviewGate(task: task, review: review)
                }
                GitSheetFailure(text: failure)
            }
            .inspectorCard()
            // The draft moved while the confirmation was up: what it named is not what would be posted.
            .onChange(of: connection.tasks[job.id]?.gate) {
                if let asked = reposting?.task, !Self.stillRetries(asked, connection.tasks[job.id]) {
                    reposting = nil
                    failure = Self.changed
                }
                guard let asked = confirming else { return }
                // Put away, or answered: nothing is up to close.
                guard desk.keys.prompt?.id == asked.prompt else { confirming = nil; return }
                guard !Self.stillCurrent(asked.task, connection.tasks[job.id]) else { return }
                desk.keys.close()
                confirming = nil
                failure = Self.changed
            }
        }
    }

    @ViewBuilder private func stuck(_ task: MachineTask) -> some View {
        if let reason = task.reason, !reason.isEmpty {
            Text(reason).font(.system(size: 11.5)).foregroundStyle(GitInk.strong)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            let buttons = Self.stuckButtons(task)
            ForEach(buttons, id: \.self) { button in
                Button(working && button == buttons.last ? "Asking…" : Self.title(button, task: task)) {
                    switch button {
                    case .stop: askToStop(task)
                    case .reviewAgain: send { await connection.reviewAgain(task) }
                    case .postAgain: askToRepost(task)
                    case .retry: send { await connection.retry(task) }
                    }
                }
                .buttonStyle(InspectorButtonStyle(tone: button == buttons.last ? .primary : .grey))
                .disabled(working)
                .help(Self.help(button, task: task))
            }
        }
        .sheet(item: $reposting) { asked in
            GitRepostSheet(pull: pull, review: asked.review, writer: desk.writer(pull), onCancel: { reposting = nil }) { shown in
                reposting = nil
                guard Self.stillRetries(asked.task, connection.tasks[asked.task.id]) else { failure = Self.changed; return }
                send { await connection.retry(asked.task, confirmed: shown) }
            }
        }
    }

    /// Asks before the machine ends or pauses it.
    private func askToStop(_ task: MachineTask) {
        let connection = connection
        desk.keys.ask(.destroy(Self.target(task, pull: pull), question: "Stop the Harness's task on \(GitPrompts.title(pull))?",
                               facts: [.init(label: "Then", value: task.state == "paused_rate_limit" ? "It stops waiting for the limit and waits for you" : "The task ends; the pull request stays as it is")],
                               verb: "Stop", as: nil, stillValid: { target in connection.tasks[target.task].map { $0.gate?.id == target.gate && $0.isStuck } ?? false }) { _ in
            send { await connection.stop(task) }
        })
    }

    /// Asks before the review is posted: the verdict GitHub records, what rides with it, and who it goes as.
    private func askToPost(_ task: MachineTask, _ review: ReviewDraft) {
        failure = nil
        let writer = desk.writer(pull)
        if let why = writer.refusal { failure = why.sentence + "."; return }
        let connection = connection
        let prompt = KeyPrompt.destroy(Self.target(task, pull: pull), question: Self.confirmTitle(review, pull: pull), facts: Self.confirmFacts(review),
                                       verb: "Post " + Self.verdict(review.event).lowercased(), as: writer.login ?? "The Harness's sign-in", tone: .plain,
                                       stillValid: { [desk] target in Self.stillCurrent(task, connection.tasks[target.task]) && desk.writer(pull) == writer }) { _ in
            send { await connection.decide(task, .approved) }
        }
        if desk.keys.ask(prompt) { confirming = (task, prompt.id) }
    }

    /// Reads the review the machine approved, then shows it before anything is sent.
    private func askToRepost(_ task: MachineTask) {
        guard !working else { return }
        working = true; failure = nil
        Task {
            let review = await connection.approvedReview(task)
            working = false
            reposting = Repost(task: task, review: review)
        }
    }

    @ViewBuilder private func reviewGate(task: MachineTask, review: ReviewDraft) -> some View {
        MachineReviewText(review: review, showAll: showComments)
        if !Self.canPost(review) {
            GitSheetFailure(text: Self.unreadableLine(review))
        }
        if sendingBack {
            TextField("What should it look at again?", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder).font(.system(size: 12)).lineLimit(2...4)
            Text("The Harness reviews it again with your note.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            if !review.comments.isEmpty || !review.threadReplies.isEmpty {
                Button(showComments ? "Show less" : "Read it all") { showComments.toggle() }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            Button(sendingBack ? "Send back" : "Send back…") {
                if sendingBack {
                    send { await connection.decide(task, .sentBack, comment: note) }
                } else { sendingBack = true }
            }
            .buttonStyle(InspectorButtonStyle(tone: .grey))
            .disabled(working || (sendingBack && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            Button(working ? "Posting…" : "Post review…") { askToPost(task, review) }
                .buttonStyle(InspectorButtonStyle(tone: .primary))
                .disabled(working || !Self.canPost(review))
                .help("Asks first, then the Harness posts exactly this to GitHub" + (desk.writer(pull).login.map { " as \($0)" } ?? " as its own sign-in"))
        }
    }

    private func send(_ call: @escaping () async -> MachineGitHubDomain.Decided) {
        guard !working else { return }
        working = true; failure = nil
        Task {
            switch await call() {
            case .done: sendingBack = false; note = ""
            case .stale: failure = Self.changed
            case .failed(let why): failure = why
            }
            working = false
        }
    }

    // MARK: Words

    /// "Review ready for you", "Fixing CI", "Watching it".
    nonisolated static func title(_ job: MachinePullFacts.Job, review: ReviewDraft?, waiting: Bool) -> String {
        if job.isWatching { return "The Harness watches it" }
        if job.state == "escalated" { return job.action.working + " stopped" }
        if job.state == "paused_rate_limit" { return job.action.working + " is paused on a usage limit" }
        if waiting { return review != nil ? "Review ready for you" : job.action.working + " · waits for you" }
        return job.action.working + " on the Harness"
    }

    /// "$0.42", or nothing yet.
    nonisolated static func facts(_ task: MachineTask?) -> String {
        guard let spent = task?.spentUsd, spent > 0 else { return "on the Harness" }
        return "the Harness · " + spent.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }

    nonisolated static func verdict(_ event: ReviewDraft.Event) -> String {
        switch event {
        case .approve: "Approve"
        case .requestChanges: "Request changes"
        case .comment, .unknown: "Comment"
        }
    }

    static func verdictInk(_ event: ReviewDraft.Event) -> Color {
        switch event {
        case .approve: InspectorInk.added
        case .requestChanges: InspectorInk.removed
        case .comment, .unknown: GitInk.strong
        }
    }

    /// "Post Request changes on web #28?"
    nonisolated static func confirmTitle(_ review: ReviewDraft, pull: GitPull) -> String {
        "Post \(verdict(review.event).lowercased()) on \(pull.repoName) #\(pull.pr.number)?"
    }

    /// What a prompt on a task was opened on.
    struct TaskTarget: KeyTarget {
        let task: String
        let gate: String?
        let name: String
        static let many = "tasks"
    }

    static func target(_ task: MachineTask, pull: GitPull) -> TaskTarget { TaskTarget(task: task.id, gate: task.gate?.id, name: GitPrompts.title(pull)) }

    /// What GitHub records of a verdict.
    nonisolated static func records(_ event: ReviewDraft.Event) -> String {
        switch event {
        case .approve: "an approval, which can satisfy the repository's rules"
        case .requestChanges: "a request for changes, which blocks merging until it's dismissed or answered"
        case .comment, .unknown: "a comment review"
        }
    }

    /// What rides with the body: "3 line comments and 2 thread replies, resolving 1".
    nonisolated static func rides(_ review: ReviewDraft) -> String {
        let comments = commentsLine(review)
        return comments.prefix(1).lowercased() + comments.dropFirst() + (review.threadReplies.isEmpty ? "" : " and " + repliesLine(review))
    }

    nonisolated static func confirmFacts(_ review: ReviewDraft) -> [KeyPrompt.Fact] {
        [.init(label: "Verdict", value: verdict(review.event)), .init(label: "GitHub records", value: records(review.event)),
         .init(label: "With the body", value: rides(review))]
    }

    /// What goes, in a line: the verdict GitHub records, what rides with it and who it goes as.
    nonisolated static func confirmMessage(_ review: ReviewDraft, as login: String? = nil) -> String {
        "GitHub records \(records(review.event)). With the body: \(rides(review)). All as \(login ?? "the Harness's sign-in")."
    }

    /// "2 thread replies, resolving 1".
    nonisolated static func repliesLine(_ review: ReviewDraft) -> String {
        let n = review.threadReplies.count, resolved = review.threadReplies.filter(\.resolve).count
        return (n == 1 ? "1 thread reply" : "\(n) thread replies") + (resolved > 0 ? ", resolving \(resolved)" : "")
    }

    /// "warm_pool.rs:42", "(old side)" for a line the change removed.
    nonisolated static func place(_ path: String?, line: Int?, side: String?) -> String {
        guard let path else { return "A thread on the pull request" }
        return path + (line.map { ":\($0)" } ?? "") + (side == "LEFT" ? " (old side)" : "")
    }

    /// Only a review shown whole is posted from here.
    nonisolated static func canPost(_ review: ReviewDraft) -> Bool { review.unreadable.isEmpty }

    nonisolated static func unreadableLine(_ review: ReviewDraft) -> String {
        let parts = review.unreadable.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        let what = review.unreadable == ["review"] ? "this review" : "this review's " + parts
        return "Luna can't read \(what), so it won't post it. Post it from the Harness's board."
    }

    /// What a stuck task offers.
    enum StuckButton: Hashable { case stop, reviewAgain, postAgain, retry }

    /// In the order drawn, the primary last. A post the head moved past is only reviewed again.
    nonisolated static func stuckButtons(_ task: MachineTask) -> [StuckButton] {
        var buttons: [StuckButton] = [.stop]
        if task.canReviewAgain { buttons.append(.reviewAgain) }
        if task.retryPostsReview { buttons.append(.postAgain) } else if !task.headMoved { buttons.append(.retry) }
        return buttons
    }

    nonisolated static func title(_ button: StuckButton, task: MachineTask) -> String {
        switch button {
        case .stop: "Stop…"
        case .reviewAgain: "Review again"
        case .postAgain: "Post the review again…"
        case .retry: "Retry"
        }
    }

    nonisolated static func help(_ button: StuckButton, task: MachineTask) -> String {
        switch button {
        case .stop: "Asks first, then ends or pauses the Harness's task"
        case .reviewAgain: "The Harness reads the pull request as it is now and drafts a new review; nothing is posted"
        case .postAgain: "Shows the review and asks first: retrying posts it to GitHub"
        case .retry: task.state == "paused_rate_limit" ? "Runs the paused stage again" : "Runs the stage that stopped again, with a fresh budget of tries"
        }
    }

    /// Whether the failed post asked about is still the one that would be retried.
    nonisolated static func stillRetries(_ asked: MachineTask, _ now: MachineTask?) -> Bool {
        guard let now else { return false }
        return now.retryPostsReview && now.gate?.id == asked.gate?.id
    }

    /// What the retry sheet says above its buttons: what goes, or why it won't be sent, and that some
    /// of it may be there already.
    nonisolated static func repostLine(_ review: ReviewDraft?, as login: String? = nil) -> String {
        let there = " It may already be on the pull request: look on GitHub first."
        // As the first Post: nothing not read whole is sent.
        guard let review else {
            return "Luna can't read the review you approved, so it won't post it. Post it from the Harness's board." + there
        }
        guard canPost(review) else { return unreadableLine(review) + there }
        return "Retrying posts the review again. " + confirmMessage(review, as: login) + there
    }

    /// Whether what the confirmation names is still what the gate would post.
    nonisolated static func stillCurrent(_ asked: MachineTask, _ now: MachineTask?) -> Bool {
        guard let now else { return false }
        return now.waitingOnYou && now.gate?.id == asked.gate?.id && now.gate?.review == asked.gate?.review
    }

    /// "3 line comments", "1 line comment", "No line comments".
    nonisolated static func commentsLine(_ review: ReviewDraft) -> String {
        switch review.comments.count {
        case 0: "No line comments"
        case 1: "1 line comment"
        case let n: "\(n) line comments"
        }
    }
}

/// "Post the review again on web #28?": the review the machine approved, shown whole, before its
/// failed post is retried. One not read whole has no button to post it.
struct GitRepostSheet: View {
    let pull: GitPull
    let review: ReviewDraft?
    var writer = MachineWriter.unsaid
    let onCancel: () -> Void
    /// Handed the review the sheet showed.
    let onPost: (ReviewDraft) -> Void

    var body: some View {
        let postable = writer.isRefused ? nil : review.flatMap { GitMachineCard.canPost($0) ? $0 : nil }
        GitSheetFrame(title: "Post the review again") {
            Text(verbatim: "\(pull.repoName) #\(pull.pr.number)").font(.system(size: 12, design: .monospaced)).foregroundStyle(GitInk.strong)
            if let review, review.unreadable != ["review"] {
                ScrollView { MachineReviewText(review: review, showAll: true) }
                    .frame(maxHeight: 260)
            }
            Text(writer.refusal.map { $0.sentence + "." } ?? GitMachineCard.repostLine(review, as: writer.login)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer()
                Button(postable == nil ? "Close" : "Cancel", action: onCancel)
                    .buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                if let postable {
                    Button("Post it again") { onPost(postable) }.buttonStyle(InspectorButtonStyle(tone: .primary))
                }
            }
            .padding(.top, 4)
        }
    }
}

/// A review as the card shows it: verdict, counts and body, and with `showAll` every line comment and thread reply.
struct MachineReviewText: View {
    let review: ReviewDraft
    let showAll: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(GitMachineCard.verdict(review.event)).font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(GitMachineCard.verdictInk(review.event).opacity(0.14), in: Capsule())
                    .foregroundStyle(GitMachineCard.verdictInk(review.event))
                Text(GitMachineCard.commentsLine(review)).font(.system(size: 11)).foregroundStyle(GitInk.strong)
                if !review.threadReplies.isEmpty {
                    Text("· " + GitMachineCard.repliesLine(review)).font(.system(size: 11)).foregroundStyle(GitInk.strong)
                }
            }
            if !review.body.isEmpty {
                // Never cut: it is what would be posted.
                Text(review.body).font(.system(size: 11.5)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if showAll {
                ForEach(Array(review.comments.enumerated()), id: \.offset) { _, c in
                    part(GitMachineCard.place(c.path, line: c.line, side: c.side) + (c.unsure == true ? " · unsure" : ""), c.body)
                }
                ForEach(Array(review.threadReplies.enumerated()), id: \.offset) { _, r in
                    part("Reply · " + GitMachineCard.place(r.path, line: r.line, side: nil) + (r.resolve ? " · resolves the thread" : ""), r.body)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(InspectorInk.approval.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func part(_ place: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: place).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
            Text(body).font(.system(size: 11.5)).textSelection(.enabled)
        }
        .padding(.top, 2)
    }
}
#endif
