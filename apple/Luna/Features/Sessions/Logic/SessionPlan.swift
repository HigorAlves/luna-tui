import Foundation
import LunaCore

/// One step of the agent's plan, as the plan strip shows it.
struct PlanStep: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case pending, active, done }
    var text: String
    var status: Status
}

/// The agent's plan, pure (docs/notch/SESSION-ROADMAP.md §2.5): read from each
/// engine's own words — Claude's `TodoWrite`, Codex's `turn/plan/updated`,
/// a checklist Apple's runner writes in its reply — and what the strip over
/// the composer says of it: the step under way, "3 of 7".
enum SessionPlan {
    /// Claude's `TodoWrite` input: `[{content, status: pending|in_progress|completed, activeForm}]`.
    nonisolated static func fromTodos(_ todos: [[String: Any]]) -> [PlanStep] {
        todos.compactMap { t in
            guard let text = (t["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let status: PlanStep.Status = switch t["status"] as? String {
            case "completed": .done
            case "in_progress": .active
            default: .pending
            }
            // The step under way reads as it is being done ("Writing the store").
            let active = (t["activeForm"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return PlanStep(text: status == .active ? active ?? text : text, status: status)
        }
    }

    /// Codex's `turn/plan/updated` `plan`: `[{step, status: pending|inProgress|completed}]`.
    nonisolated static func fromCodex(_ plan: JSONValue?) -> [PlanStep] {
        (plan?.array ?? []).compactMap { s in
            guard let text = s["step"]?.string, !text.isEmpty else { return nil }
            let status: PlanStep.Status = switch s["status"]?.string {
            case "completed": .done
            case "inProgress": .active
            default: .pending
            }
            return PlanStep(text: text, status: status)
        }
    }

    /// A Markdown checklist in a reply (Apple's runner): `- [x]` done, `- [ ]` not; the first open one under way.
    nonisolated static func fromChecklist(_ text: String) -> [PlanStep] {
        var steps: [PlanStep] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("- [") || l.hasPrefix("* ["), l.count > 6 else { continue }
            let mark = l[l.index(l.startIndex, offsetBy: 3)]
            let body = l.dropFirst(6).trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty, "xX ".contains(mark) else { continue }
            steps.append(PlanStep(text: body, status: mark == " " ? .pending : .done))
        }
        guard steps.count >= 2 else { return [] }
        if !steps.contains(where: { $0.status == .active }), let i = steps.firstIndex(where: { $0.status == .pending }) {
            steps[i].status = .active
        }
        return steps
    }

    /// The step the strip leads with: the one under way, else the next, else the last.
    nonisolated static func current(_ steps: [PlanStep]) -> (index: Int, step: PlanStep)? {
        guard !steps.isEmpty else { return nil }
        let i = steps.firstIndex { $0.status == .active } ?? steps.firstIndex { $0.status == .pending } ?? steps.count - 1
        return (i, steps[i])
    }

    /// "3 of 7": the step's place, counting from one.
    nonisolated static func place(_ steps: [PlanStep]) -> String? {
        current(steps).map { "\($0.index + 1) of \(steps.count)" }
    }

    nonisolated static func done(_ steps: [PlanStep]) -> Int { steps.filter { $0.status == .done }.count }
}
