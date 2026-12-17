import Foundation

/// What went wrong talking to the machine, in words a person can be shown.
public enum MachineError: Error, Equatable, Sendable {
    /// Nothing answered at the machine's address: it isn't running.
    case unreachable(String, at: String = MachineEndpoint.default.label)
    /// The request went out and no answer came in time: the machine may still be doing it.
    case noAnswer
    /// No token to send: the file the machine writes isn't there.
    case noToken(path: String)
    /// No token is kept for a machine that isn't on this Mac.
    case noRemoteToken(at: String)
    /// The address set for the machine can't be used; nothing was sent.
    case badEndpoint(MachineEndpoint.Problem)
    /// The machine refused the token (`unauthorized`).
    case unauthorized
    /// The machine answered `{ error, message }` with this status: its stable code and its sentence, and
    /// on a conflict the item as it is now (`refusal`, `current(as:)`).
    case api(status: Int, code: String, message: String, current: WireValue? = nil)
    /// A part of a route or a key that can't be sent as it is; nothing was sent.
    case unsendable
    /// The machine answered something this build can't read.
    case undecodable(String)

    /// The machine's stable code (`not_ready`, `github_failed`, `outside_repos`…), when it gave one.
    public var code: String? {
        switch self {
        case .api(_, let code, _, _): code
        case .unauthorized: "unauthorized"
        default: nil
        }
    }

    /// The machine said no, or nothing was sent: what was asked wasn't done. Any other may have been.
    public var isRefusal: Bool {
        switch self {
        case .api(let status, _, _, _): (400..<500).contains(status)
        case .unauthorized, .noToken, .noRemoteToken, .badEndpoint, .unsendable: true
        case .unreachable, .noAnswer, .undecodable: false
        }
    }

    /// A sentence for a person.
    public var message: String {
        switch self {
        case .unreachable(_, let label): "The Harness isn't running at \(label)."
        case .noAnswer: "The Harness hasn't answered yet. It may still be doing it: look at the list before trying again."
        case .noToken(let path): "The Harness's token isn't at \(path). Start the Harness once (`make up` in the Luna repository)."
        case .noRemoteToken(let label): "Luna has no token for the Harness at \(label)."
        case .badEndpoint(let problem): problem.message
        case .unauthorized: "The Harness refused Luna's token."
        case .api(_, _, let message, _): message
        case .unsendable: "Luna couldn't put that into a request, so nothing was sent."
        case .undecodable(let what): "The Harness answered something Luna can't read (\(what))."
        }
    }
}
