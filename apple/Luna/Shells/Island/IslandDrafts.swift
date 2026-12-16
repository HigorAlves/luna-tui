import Foundation
import Observation

/// An email being written for a dropped file.
struct MailDraft: Equatable {
    var to = ""
    var subject = ""
    var body = ""
    /// Why the last try did not send, shown under the fields.
    var status = ""
    /// The file it was started for. Another file starts another email.
    fileprivate(set) var fileName: String?
    /// It went. What was written stays until the next email begins, so the
    /// composer does not empty while it fades out.
    fileprivate(set) var wasSent = false
}

/// A coach drill under way: three sentences to fix, one at a time.
struct DrillDraft: Equatable {
    var index = 0
    var typed = ""
    /// Each sentence checked so far: right or not.
    var results: [Bool] = []
    var practising = false
}

/// What the user has typed, or unfolded, on the island and not sent yet.
///
/// A tab is mounted only while it shows (`IslandMount`), so `@State` holding
/// a half-written message would go with the tab the moment the user looked at
/// another one. It lives here instead, and lasts until it is sent.
@MainActor
@Observable
final class IslandDrafts {
    static let shared = IslandDrafts()

    /// The chat's unsent message.
    var chat = ""

    /// Quick capture's line, not yet added (⌃⌥Q).
    var capture = ""

    /// The coach's drill: which sentence, what was typed, and how each went.
    var drill = DrillDraft()

    /// The email being written.
    var mail = MailDraft()

    /// The approval whose whole command is unfolded. Another approval is
    /// another id, so it starts folded.
    var unfoldedApproval: UUID?

    /// Only one question waits at a time (`IslandState.pendingQuestion`), so one
    /// answer is kept, with the question it is for.
    private var answer: (question: String, text: String) = ("", "")

    /// What is ticked on a multi-select question, with the step it is for
    /// (`PendingQuestion.stepId`).
    private var ticked: (step: String, picks: Set<String>) = ("", [])

    /// Unsent messages to sessions, by session id.
    private var messages: [String: String] = [:]
    /// What `@` picked into those messages, by session id (`SessionMentions`).
    private var picked: [String: [SessionMention]] = [:]

    // MARK: - Mail

    /// Starts an email for a dropped file, its name as the subject. The same
    /// file again finds what was already written, unless that was sent.
    func beginMail(forFile name: String?) {
        guard mail.fileName != name || mail.wasSent else { return }
        mail = MailDraft(subject: name ?? "", fileName: name)
    }

    /// The email went: the next one starts empty, even for the same file.
    func mailSent() {
        mail.wasSent = true
    }

    // MARK: - Answers

    /// What has been typed in answer to a question; nothing for any other.
    func answer(to question: String) -> String {
        answer.question == question ? answer.text : ""
    }

    func setAnswer(_ text: String, to question: String) {
        answer = (question, text)
    }

    /// What is ticked on a question step; nothing for any other.
    func picks(for step: String) -> Set<String> {
        ticked.step == step ? ticked.picks : []
    }

    func togglePick(_ option: String, for step: String) {
        var picks = picks(for: step)
        if picks.remove(option) == nil { picks.insert(option) }
        ticked = (step, picks)
    }

    // MARK: - Sessions

    /// What has been typed to a session.
    func message(to session: String) -> String {
        messages[session] ?? ""
    }

    func setMessage(_ text: String, to session: String) {
        messages[session] = text.isEmpty ? nil : text
    }

    /// The tickets, pull requests, issues and threads `@` picked into a session's message.
    func mentions(for session: String) -> [SessionMention] {
        picked[session] ?? []
    }

    func setMentions(_ mentions: [SessionMention], for session: String) {
        picked[session] = mentions.isEmpty ? nil : mentions
    }
}
