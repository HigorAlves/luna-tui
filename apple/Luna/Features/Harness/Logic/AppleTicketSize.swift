import Foundation

/// Whether a ticket looks too big for Apple Intelligence, and why, in the
/// words `HarnessApple.dc.html` panel 3 lists: "6 subtasks and 4 acceptance
/// criteria", "Its recipe, orc flow, plans and opens a pull request". Pure
/// and conservative: a ticket says it is big only by what it plainly holds;
/// no model is asked.
enum AppleTicketSize {
    /// More subtasks or criteria than this is a ticket for a bigger model.
    nonisolated static let maxSteps = 3
    /// A description longer than this many words.
    nonisolated static let maxWords = 250

    /// The reasons, in the study's order; nil when the ticket looks small.
    nonisolated static func looksBig(task: BoardTask, recipe: HarnessRecipe) -> [String]? {
        var reasons: [String] = []
        let subtasks = task.checklist.count, criteria = task.acceptance.count
        if subtasks > maxSteps || criteria > maxSteps {
            let parts = [count(subtasks, "subtask"), count(criteria, "acceptance criterion", plural: "acceptance criteria")].compactMap { $0 }
            reasons.append(parts.joined(separator: " and "))
        }
        if let what = recipeReach(recipe) { reasons.append("Its recipe, \(recipe.name), \(what)") }
        let words = task.brief.split { $0.isWhitespace || $0.isNewline }.count
        if words > maxWords { reasons.append("A long description: \(words) words") }
        return reasons.isEmpty ? nil : reasons
    }

    /// "plans and opens a pull request", "plans its work", "opens a pull
    /// request"; nil for a recipe that sends the ticket as it is.
    nonisolated static func recipeReach(_ recipe: HarnessRecipe) -> String? {
        let text = ([recipe.start] + recipe.phases).joined(separator: "\n").lowercased()
        let words = Set(text.split { !$0.isLetter }.map(String.init))
        let plans = !words.isDisjoint(with: ["plan", "plans", "planning", "planned"])
        let pr = text.contains("pull request") || text.contains("gh pr") || words.contains("pr") || words.contains("prs")
        switch (plans, pr) {
        case (true, true): return "plans and opens a pull request"
        case (true, false): return "plans its work"
        case (false, true): return "opens a pull request"
        case (false, false): return nil
        }
    }

    nonisolated private static func count(_ n: Int, _ one: String, plural: String? = nil) -> String? {
        guard n > 0 else { return nil }
        return n == 1 ? "1 \(one)" : "\(n) \(plural ?? one + "s")"
    }
}

/// What Start does with a ticket on Apple Intelligence, as Settings →
/// Start on this Mac → Bigger tickets says (`HarnessSettings.BiggerTickets`).
enum AppleStartGate: Equatable, Sendable {
    /// Start, as any other ticket.
    case start
    /// Start anyway, and the ticket notes it looked big.
    case startNoting([String])
    /// Ask first: the sheet, its reasons, and the offer.
    case ask([String], offer: HarnessChoice)

    nonisolated static func decide(task: BoardTask, recipe: HarnessRecipe, settings: HarnessSettings) -> AppleStartGate {
        guard settings.biggerTickets != .neverAsk, let reasons = AppleTicketSize.looksBig(task: task, recipe: recipe) else { return .start }
        switch settings.biggerTickets {
        case .ask: return .ask(reasons, offer: settings.biggerTicketsOffer == .apple ? .claudeCode : settings.biggerTicketsOffer)
        case .startAnyway: return .startNoting(reasons)
        case .neverAsk: return .start
        }
    }

    /// The status comment a big ticket started on Apple anyway carries.
    nonisolated static func note(_ reasons: [String]) -> String {
        "Started on Apple Intelligence though it looks big: " + reasons.map { $0.prefix(1).lowercased() + $0.dropFirst() }.joined(separator: "; ") + "."
    }
}

/// The question at Start (`HarnessApple.dc.html` panel 3) as the sheet shows
/// it: Start on Apple anyway, or run on the offer. A view of
/// `RunController.gateQuestion`, never held on its own.
struct AppleStartQuestion: Identifiable, Equatable, Sendable {
    let taskId: UUID
    /// "LUNA-41 · Move the board onto eight stages".
    let ticket: String
    let reasons: [String]
    let offer: HarnessChoice
    var title: String = AppleStartQuestion.title
    var id: UUID { taskId }

    nonisolated static let title = "This ticket may be too much for Apple Intelligence"
    nonisolated static let anyway = "Start on Apple anyway"
    nonisolated static func runOn(_ offer: HarnessChoice) -> String { "Run on \(offer.name)" }
}

extension HarnessStartGate {
    /// Apple Intelligence's question at Start: a ticket on `.apple` that
    /// looks big, with Bigger tickets on Ask, is held for the click
    /// (`AppleStartGate.decide`); every other Start goes through. Start anyway
    /// (the click or the setting) is noted on the ticket at launch.
    static let apple = HarnessStartGate { input in
        guard input.choice == .apple else { return .allow }
        switch AppleStartGate.decide(task: input.task, recipe: input.recipe, settings: input.settings) {
        case .start, .startNoting: return .allow
        case .ask(let reasons, let offer):
            return .ask(Question(title: AppleStartQuestion.title, reasons: reasons, anyway: .apple, offer: offer))
        }
    }
}
