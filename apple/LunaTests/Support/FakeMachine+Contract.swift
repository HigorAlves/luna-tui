import Foundation
import LunaMachine

/// What the contract (RFC 0015) adds to the machine: its stream messages, its refusals, its settings and
/// credentials. Over `FakeMachine`, so a domain's suite scripts only its own routes.
extension FakeMachine {
    // MARK: The stream

    func entity(_ kind: StreamEntity.Kind, _ id: String, seq: Int, _ value: String) {
        send("entity.updated", #"{"type":"entity.updated","entity":"\#(kind.rawValue)","id":"\#(id)","seq":\#(seq),"value":\#(value)}"#)
    }
    func entityDeleted(_ kind: StreamEntity.Kind, _ id: String, seq: Int) {
        send("entity.deleted", #"{"type":"entity.deleted","entity":"\#(kind.rawValue)","id":"\#(id)","seq":\#(seq)}"#)
    }
    /// `details` are the message's own fields: `#""site":"acme.atlassian.net""#`.
    func changed(_ area: MachineChange.Area, _ details: String = "") {
        send("\(area.rawValue).changed", #"{"type":"\#(area.rawValue).changed"\#(details.isEmpty ? "" : "," + details)}"#)
    }
    /// The next streams begin with a reset in place of a replay.
    func resets(to seq: Int, reason: StreamMessage.ResetReason = .pruned) {
        replay([("reset", #"{"type":"reset","seq":\#(seq),"reason":"\#(reason.rawValue)"}"#)])
    }

    // MARK: Refusals

    /// `{ error, message, current? }`, as the contract writes them.
    func refuse(_ key: String, _ status: Int = 409, _ code: String, message: String = "no", current: String? = nil) {
        answer(key, status, Self.refusal(code, message, current))
    }
    static func refusal(_ code: String, _ message: String, _ current: String? = nil) -> String {
        #"{"error":"\#(code)","message":"\#(message)"\#(current.map { #","current":"# + $0 } ?? "")}"#
    }

    // MARK: Settings

    /// An area as the machine keeps it: read, and patched on its rev (409 `stale_rev` on another, 428 on none).
    func settings(_ area: MachineSettingsArea.Name, rev: Int = 1, enabled: Bool = false, values: [String: WireValue] = [:]) {
        let kept = KeptSettings(area: area, rev: rev, enabled: enabled, values: values)
        let path = "/settings/\(area.rawValue)"
        respond("GET \(path)") { _ in (200, kept.body) }
        respond("PATCH \(path)") { call in
            guard let rev = call.headers["If-Match"].flatMap({ Int($0) }) else { return (428, Self.refusal("precondition_required", "If-Match")) }
            return kept.patch(call.json, rev: rev) ? (200, kept.body) : (409, Self.refusal("stale_rev", "changed", kept.body))
        }
    }

    /// `GET /settings/credentials`, each as the machine would say it.
    func credentials(_ each: String...) {
        answer("GET /settings/credentials", 200, #"{"credentials":[\#(each.joined(separator: ","))]}"#)
    }
    static func credential(_ id: String, kind: MachineCredential.Kind, set: Bool = true, last4: String? = "9f2a", identity: String = "null") -> String {
        #"{"id":"\#(id)","kind":"\#(kind.rawValue)","set":\#(set),"last4":\#(last4.map { "\"\($0)\"" } ?? "null"),"source":"store","host":null,"identity":\#(identity),"scopes":null,"updatedAt":null,"problem":null}"#
    }
}

private final class KeptSettings: @unchecked Sendable {
    private let lock = NSLock()
    private let area: MachineSettingsArea.Name
    private var rev: Int
    private var enabled: Bool
    private var values: [String: WireValue]

    init(area: MachineSettingsArea.Name, rev: Int, enabled: Bool, values: [String: WireValue]) {
        (self.area, self.rev, self.enabled, self.values) = (area, rev, enabled, values)
    }

    var body: String {
        lock.withLock {
            let whole: WireValue = .object(["area": .string(area.rawValue), "rev": .int(rev), "enabled": .bool(enabled), "values": .object(values)])
            return String(decoding: (try? JSONEncoder().encode(whole)) ?? Data(), as: UTF8.self)
        }
    }

    func patch(_ body: WireValue?, rev asked: Int) -> Bool {
        lock.withLock {
            guard asked == rev, case .object(let patch)? = body else { return false }
            if case .bool(let on)? = patch["enabled"] { enabled = on }
            if case .object(let some)? = patch["values"] { values.merge(some) { $1 } }
            rev += 1
            return true
        }
    }
}
