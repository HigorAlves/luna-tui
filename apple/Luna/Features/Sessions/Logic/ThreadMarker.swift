import Foundation

/// A line in the thread where the session changed course: drawn as a quiet divider, saved with the session.
enum ThreadMarker: Equatable, Sendable {
    case stopped
    case model(String)
    case mode(String)
    /// The context before and after, as far as they are known: the count before is the last one
    /// read, the count after the next one to arrive.
    case compacted(before: Int?, after: Int?)
    case refused(String)
    /// Something Luna did for the session on your say-so: an armed send sent or skipped, autopilot's answer.
    case note(String)

    /// What a saved marker keeps beside its words (`SavedSession.Message.toolKind`).
    enum Kind: String, Sendable {
        case stopped, model, mode, compacted, refused, note
    }

    nonisolated var kind: Kind {
        switch self {
        case .stopped: .stopped
        case .model: .model
        case .mode: .mode
        case .compacted: .compacted
        case .refused: .refused
        case .note: .note
        }
    }

    nonisolated var words: String {
        switch self {
        case .stopped: "You stopped the turn"
        case .model(let m): "Model changed to \(m)"
        case .mode(let m): "Mode changed to \(m)"
        case .compacted(let b?, let a?): "Compacted: \(Self.k(b)) → \(Self.k(a))"
        case .compacted(let b?, nil): "Compacted from \(Self.k(b))"
        case .compacted(nil, let a?): "Compacted to \(Self.k(a))"
        case .compacted(nil, nil): "Compacted"
        case .refused(let why): "A hook refused the prompt: \(why)"
        case .note(let words): words
        }
    }

    nonisolated private static func k(_ n: Int) -> String { n >= 1000 ? "\(n / 1000)K" : "\(n)" }
}
