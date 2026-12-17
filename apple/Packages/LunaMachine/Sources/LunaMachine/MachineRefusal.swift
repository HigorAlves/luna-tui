import Foundation

/// The machine's refusals by the contract's codes ("Errors"). The sentence for a person is the error's
/// `message`, always the machine's own.
public enum MachineRefusal: Equatable, Sendable {
    /// A field the PATCH names changed after `If-Match`; the item as it is now.
    case staleSeq(current: WireValue?)
    /// A settings area changed after `If-Match`.
    case staleRev(current: WireValue?)
    /// The gate is not the open one.
    case staleGate
    case invalidTransition, illegalMove
    /// A session holds the ticket.
    case localSession
    case sessionHeld, sessionMismatch
    /// The key came with another body.
    case idempotencyConflict
    /// The first request with this key has no recorded answer: a person decides.
    case idempotencyPending
    case idTaken
    /// Several are configured and the write names none.
    case siteRequired, workspaceRequired
    case noAccount, identityTaken, noSecret, limitTooLow
    case preconditionRequired, reasonRequired, unknownRef, unsupportedHost
    /// The machine has no token, so it keeps no credential.
    case tokenRequired
    /// A code this build has no name for.
    case other(String)

    init(code: String, current: WireValue?) {
        self = switch code {
        case "stale_seq": .staleSeq(current: current)
        case "stale_rev": .staleRev(current: current)
        case "stale_gate": .staleGate
        case "invalid_transition": .invalidTransition
        case "illegal_move": .illegalMove
        case "local_session": .localSession
        case "session_held": .sessionHeld
        case "session_mismatch": .sessionMismatch
        case "idempotency_conflict": .idempotencyConflict
        case "idempotency_pending": .idempotencyPending
        case "id_taken": .idTaken
        case "site_required": .siteRequired
        case "workspace_required": .workspaceRequired
        case "no_account": .noAccount
        case "identity_taken": .identityTaken
        case "no_secret": .noSecret
        case "limit_too_low": .limitTooLow
        case "precondition_required": .preconditionRequired
        case "reason_required": .reasonRequired
        case "unknown_ref": .unknownRef
        case "unsupported_host": .unsupportedHost
        case "token_required": .tokenRequired
        default: .other(code)
        }
    }
}

extension MachineError {
    /// What the machine refused, by name; nil when it didn't answer a refusal.
    public var refusal: MachineRefusal? {
        guard case .api(_, let code, _, let current) = self else { return nil }
        return MachineRefusal(code: code, current: current)
    }

    /// A conflict's item as the machine has it now.
    public var current: WireValue? {
        if case .api(_, _, _, let current) = self { current } else { nil }
    }

    public func current<T: Decodable>(as type: T.Type = T.self) -> T? { try? current?.decoded(as: type) }
}

extension MachineError {
    /// The machine says it has no such route (an older machine), which is no failure of the read:
    /// a timeout, a refused token or a 5xx never is.
    public var isUnsupported: Bool {
        if case .api(404, _, _, _) = self { true } else { false }
    }
}
