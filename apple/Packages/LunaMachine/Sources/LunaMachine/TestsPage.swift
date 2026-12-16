import Foundation

/// The Tests tab as luna-tui's Tests section draws it: the plan's scenarios grouped by the criterion each proves, with what verifying
/// said of each. Read-only. Pure; before any verdict exists every case is pending.
public struct TestsPage: Equatable, Sendable {
    public struct Case: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// "happy", "edge", "failure".
        public let kind: String?
        public let layer: String?
        public let approach: String
        public let verdict: TaskTests.Verdict
        /// "S1 edge · e2e".
        public var tag: String { [[id == title ? nil : id, kind].compactMap { $0 }.joined(separator: " "), layer].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    }
    public struct Group: Equatable, Sendable, Identifiable {
        /// "C1"; nil for the cases that name no criterion.
        public let criterionId: String?
        public let text: String
        public let cases: [Case]
        public var id: String { criterionId ?? text }
    }

    public static let loose = "(no criterion)"

    public let groups: [Group]
    public var cases: [Case] { groups.flatMap(\.cases) }
    public var total: Int { cases.count }
    /// Cases verifying has judged.
    public var judged: Int { cases.count { $0.verdict == .pass || $0.verdict == .fail } }
    public var passed: Int { cases.count { $0.verdict == .pass } }

    /// "3 cases over 2 criteria · verifying 1/2".
    public var summary: String {
        let n = total, m = groups.count
        let head = "\(n) case\(n == 1 ? "" : "s") over \(m) criteri\(m == 1 ? "on" : "a")"
        return judged > 0 ? "\(head) · verifying \(passed)/\(judged)" : head
    }

    public init?(_ ticket: MachineTicket, _ detail: TicketDetail?) {
        let results = detail?.tests?.cases ?? []
        func verdict(_ id: String, _ title: String) -> TaskTests.Verdict {
            (results.first { $0.id == id } ?? results.first { $0.title == title })?.verdict ?? .pending
        }
        var groups: [Group] = []
        if let page = PlanPage(ticket, detail), !page.scenarios.isEmpty {
            func make(_ s: PlanPage.Scenario) -> Case {
                Case(id: s.id, title: s.title, kind: s.kind, layer: s.layer, approach: s.approach, verdict: verdict(s.id, s.title))
            }
            var placed = Set<String>()
            for criterion in page.criteria where !criterion.scenarios.isEmpty {
                placed.formUnion(criterion.scenarios.map(\.id))
                groups.append(Group(criterionId: criterion.id, text: criterion.text, cases: criterion.scenarios.map(make)))
            }
            let rest = page.scenarios.filter { !placed.contains($0.id) }
            if !rest.isEmpty { groups.append(Group(criterionId: nil, text: Self.loose, cases: rest.map(make))) }
        } else if !results.isEmpty {
            var order: [String?] = []
            for c in results where !order.contains(c.criterion) { order.append(c.criterion) }
            groups = (order.filter { $0 != nil } + order.filter { $0 == nil }).map { criterion in
                Group(criterionId: nil, text: criterion ?? Self.loose, cases: results.filter { $0.criterion == criterion }.map {
                    Case(id: $0.id, title: $0.title, kind: $0.type, layer: $0.layer, approach: "", verdict: $0.verdict)
                })
            }
        }
        guard !groups.isEmpty else { return nil }
        self.groups = groups
    }
}
