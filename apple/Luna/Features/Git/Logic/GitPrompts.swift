import Foundation

/// What Git asks before it sends anything while the Luna machine reads GitHub: each names the pull
/// request, who it goes as and what goes, and is answered only while that still holds. Merge, Close
/// and a review are y's alone.
@MainActor
enum GitPrompts {
    /// What a prompt was opened on: the pull request, its head, and who the write goes as.
    struct Target: KeyTarget {
        let pull: PullTarget
        let writer: MachineWriter.Name
        var name: String { pull.name }
        static let many = PullTarget.many
    }

    static func target(_ pull: GitPull, as writer: MachineWriter) -> Target {
        Target(pull: PullTarget(repo: pull.repoName, number: pull.pr.number, head: pull.pr.machine?.head ?? ""), writer: writer.name)
    }

    static func merge(_ pull: GitPull, policy: GitMergePolicy, as writer: MachineWriter, stillValid: @escaping @MainActor (Target) -> Bool,
                      answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        .destroy(target(pull, as: writer), question: "Merge \(title(pull)) into \(base(pull))?",
                 facts: [.init(label: "Method", value: policy.methodLine), .init(label: "Branch", value: policy.branchLine)],
                 verb: "Merge", as: writer.login, tone: .plain, stillValid: stillValid) { _ in answer() }
    }

    static func close(_ pull: GitPull, as writer: MachineWriter, stillValid: @escaping @MainActor (Target) -> Bool,
                      answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        .destroy(target(pull, as: writer), question: "Close \(title(pull)) without merging it?", facts: [.init(label: "Branch", value: "Stays")],
                 verb: "Close", as: writer.login, stillValid: stillValid) { _ in answer() }
    }

    /// Where it lands is the machine's: under the folder it sees, by the repository's name.
    static func clone(_ pull: GitPull, as writer: MachineWriter, stillValid: @escaping @MainActor (Target) -> Bool,
                      answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        KeyPrompt(target(pull, as: writer), question: "Clone \(pull.pr.repository) on the Harness?",
                  facts: [.init(label: "Into", value: "Its repositories folder, as \(pull.repoName)")],
                  verb: "Clone", as: writer.login, accepts: .yOrReturn, stillValid: stillValid) { _, _ in answer() }
    }

    static func comment(_ body: String, on pull: GitPull, as writer: MachineWriter, again: Bool = false, stillValid: @escaping @MainActor (Target) -> Bool,
                        answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        KeyPrompt(target(pull, as: writer), question: "Comment on \(title(pull))?", facts: [.init(label: "Says", value: body)] + there(again),
                  verb: again ? "Comment again" : "Comment", as: writer.login, accepts: .yOnly, stillValid: stillValid) { _, _ in answer() }
    }

    static func reply(_ body: String, to thread: GitThread, on pull: GitPull, as writer: MachineWriter, again: Bool = false,
                      stillValid: @escaping @MainActor (Target) -> Bool, answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        KeyPrompt(target(pull, as: writer), question: "Reply on \(title(pull))?",
                  facts: [.init(label: "Thread", value: thread.place), .init(label: "Says", value: body)] + there(again),
                  verb: again ? "Reply again" : "Reply", as: writer.login, accepts: .yOnly, stillValid: stillValid) { _, _ in answer() }
    }

    static func resolve(_ thread: GitThread, on pull: GitPull, as writer: MachineWriter, stillValid: @escaping @MainActor (Target) -> Bool,
                        answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        KeyPrompt(target(pull, as: writer), question: "Resolve this thread on \(title(pull))?",
                  facts: [.init(label: "Thread", value: thread.place), .init(label: "By", value: thread.author)],
                  verb: "Resolve", as: writer.login, accepts: .yOrReturn, stillValid: stillValid) { _, _ in answer() }
    }

    static func rerun(_ failed: [String], on pull: GitPull, as writer: MachineWriter, stillValid: @escaping @MainActor (Target) -> Bool,
                      answer: @escaping @MainActor () -> Void) -> KeyPrompt {
        KeyPrompt(target(pull, as: writer), question: "Run the failed checks of \(title(pull)) again?",
                  facts: [.init(label: failed.count == 1 ? "Failed" : "Failed · \(failed.count)", value: failed.prefix(6).joined(separator: ", ") + (failed.count > 6 ? "…" : ""))],
                  verb: "Run again", as: writer.login, accepts: .yOrReturn, stillValid: stillValid) { _, _ in answer() }
    }

    /// A post the machine has no answer recorded for.
    private static func there(_ again: Bool) -> [KeyPrompt.Fact] {
        again ? [.init(label: "It may be there", value: "Look on GitHub first: the Harness can't tell whether it was posted")] : []
    }

    static func title(_ pull: GitPull) -> String { "\(pull.repoName) #\(pull.pr.number)" }
    private static func base(_ pull: GitPull) -> String { pull.pr.base.isEmpty ? "its base" : pull.pr.base }
}

extension MachineWriter {
    /// Who, as a prompt keeps it to compare.
    struct Name: Hashable, Sendable { let login: String? }
    var name: Name { Name(login: login) }
}

/// A review thread on a pull request, as Git's inspector lists it.
struct GitThread: Identifiable, Hashable, Sendable {
    struct Comment: Hashable, Sendable {
        let author: String
        let body: String
        let at: Date?
    }
    let id: String
    let path: String?
    let line: Int?
    var resolved = false
    /// The code moved on since.
    var outdated = false
    var comments: [Comment] = []

    var author: String { comments.first?.author ?? "someone" }
    /// "register.js:88", or that it is on the whole of it.
    var place: String {
        guard let path else { return "On the pull request" }
        return (path as NSString).lastPathComponent + (line.map { ":\($0)" } ?? "")
    }
}
