import Foundation
import BuddyEngine

/// Who the user talks to, and who they are: every engine's instructions name both.
struct ChatPersona: Equatable, Sendable {
    var buddy: BuddyID
    /// The user's first name, empty when the Mac does not know it.
    var userName: String
}

/// One message for an engine: the question, the window or file in view (the
/// engine sends it once), and which engine the router chose.
struct ChatTurn: Equatable, Sendable {
    var query: String
    var context: PromptContext?
    var engine: AssistantEngine
    var persona: ChatPersona
}

/// What has come of a reply so far. `text` is all of it, not the latest piece;
/// `mood` arrives with the end, when the engine chose one.
struct ChatChunk: Equatable, Sendable {
    var text: String
    var mood: BuddyReply.Mood? = nil
}

/// Why an engine has no answer, in words the chat can show.
enum ChatEngineError: Error, Equatable, LocalizedError {
    /// Apple's engines read text for now: a PDF or an image is Claude's.
    case needsClaude
    /// Apple's model declined (its guardrails, or a refusal).
    case refused
    case privateCloudQuota(resetDate: Date?)
    /// Private Cloud cannot be reached, or Luna is not approved for it yet.
    case privateCloudUnavailable
    /// Tests run inside Luna.app: no model is ever asked there.
    case noModelInTests
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .needsClaude: "I can read text files for now, not PDFs or images."
        case .refused: "I can't help with that one."
        case .privateCloudQuota: AssistantNotice.privateCloudQuota(resetDate: nil).message
        case .privateCloudUnavailable: "Apple's Private Cloud can't be reached right now."
        case .noModelInTests: "No model answers in tests."
        case .failed(let message): message
        }
    }
}

/// An engine the chat can talk to. One conversation at a time, kept by the
/// engine itself until `reset()`.
@MainActor
protocol ChatEngine: AnyObject {
    /// The reply to `turn`, as it comes.
    func stream(_ turn: ChatTurn) -> AsyncThrowingStream<ChatChunk, Error>
    /// Starts a new conversation.
    func reset()
    /// Gets ready to answer, when the chat comes into view.
    func prewarm(for persona: ChatPersona)
}

extension ChatEngine {
    func prewarm(for persona: ChatPersona) {}
}
