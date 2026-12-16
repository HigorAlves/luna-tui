import Foundation

/// The board's eight stages, the machine's: what each is for and the group it
/// sits in. A card's `columnId` is a stage's raw value.
enum BoardStage: String, CaseIterable, Sendable {
    case intake, triage, plan, build, verify, evidence, ship, done

    /// Planning · Make · Ship, the headers over the columns.
    enum Group: String, CaseIterable, Sendable {
        case plan, make, ship

        var label: String {
            switch self {
            case .plan: "Planning"
            case .make: "Make"
            case .ship: "Ship"
            }
        }
    }

    var group: Group {
        switch self {
        case .intake, .triage, .plan: .plan
        case .build, .verify, .evidence: .make
        case .ship, .done: .ship
        }
    }

    var name: String {
        switch self {
        case .intake:   "Intake"
        case .triage:   "Triage"
        case .plan:     "Plan"
        case .build:    "Build"
        case .verify:   "Verify"
        case .evidence: "Evidence"
        case .ship:     "Ship"
        case .done:     "Done"
        }
    }

    /// An SF Symbol.
    var symbol: String {
        switch self {
        case .intake:   "tray"
        case .triage:   "line.3.horizontal.decrease"
        case .plan:     "list.clipboard"
        case .build:    "hammer"
        case .verify:   "checklist"
        case .evidence: "camera"
        case .ship:     "shippingbox"
        case .done:     "checkmark.circle"
        }
    }

    /// What the stage is for, in a line.
    var purpose: String {
        switch self {
        case .intake:   "Everything lands here, and waits to be started."
        case .triage:   "The Harness reads it: what it is, how big, what it still needs to know."
        case .plan:     "The plan and its tests. They wait for your approval."
        case .build:    "The Harness, or a session of yours, builds it."
        case .verify:   "Review, the tests and CI on the pull request."
        case .evidence: "Proof it works: screenshots, a recording, each criterion checked."
        case .ship:     "Waits for your approval, then for its pull request to merge."
        case .done:     "Merged, closed or archived. Fades after the Done window."
        }
    }
}
