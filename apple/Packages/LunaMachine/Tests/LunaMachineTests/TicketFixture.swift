import Foundation
@testable import LunaMachine

/// A ticket as the machine writes one (contract: "The ticket"), with the fields a test sets on top.
enum TicketFixture {
    static let id = "0f8c1d1e-0000-4000-8000-000000000014"
    static let base: [String: WireValue] = [
        "id": .string(id), "title": "Resume sessions", "description": "Use --resume.", "criteria": ["The row comes back"], "repoPath": "/repos/app",
        "repo": "github.com/acme/app", "source": ["kind": "luna", "by": "person"], "route": "feature", "state": "draft", "column": "Intake", "number": 14,
        "waitingOnYou": false, "running": false, "queued": false, "resumeTo": nil, "reason": nil, "spentUsd": nil, "workedMs": nil, "seq": 4182,
        "projectId": "0f8c1d1e-0000-4000-8000-00000000000a", "labels": ["l1"], "dueAt": nil, "manualPriority": "high", "estimateMinutes": 45,
        "day": "2026-12-01", "dayOrder": 1, "startMinute": nil, "order": 2, "recurrenceId": nil, "eventRef": nil, "recipeId": nil,
        "actualSeconds": 0, "rolledCount": 0, "lastRoll": nil, "execution": "pipeline", "session": nil, "hold": nil, "gate": nil, "stages": [:],
        "actions": [["id": "start", "allowed": true, "reason": nil, "confirm": nil]],
        "moves": [["to": "Intake", "allowed": false, "reason": "The ticket is already in Intake.", "confirm": nil],
                  ["to": "Triage", "allowed": true, "reason": nil, "confirm": nil],
                  ["to": "Plan", "allowed": false, "reason": "A ticket starts in Triage. Move it there to start it.", "confirm": nil]],
        "createdAt": "2026-12-01T10:00:00.000Z", "updatedAt": "2026-12-01T10:05:00.000Z",
    ]

    static func wire(_ changes: [String: WireValue] = [:]) -> WireValue { .object(base.merging(changes) { $1 }) }
    static func ticket(_ changes: [String: WireValue] = [:]) -> MachineTicket { try! wire(changes).decoded() }
}
