import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A prompt holds what it was opened on and answers with it, once it still
/// holds. Destructive ones take y alone, a gate's takes y or ↩; esc drops it
/// whole. Its body is nothing, words, a list or rows.
@MainActor
struct KeyPromptTests {
    @MainActor final class Told {
        var replies: [KeyPrompt.Reply] = []
        var queries: [String] = []
        var still = true
    }

    private let told = Told()
    private let ticket = TicketTarget(id: "t1", name: "LUNA-1", seq: 7)
    private var gate: GateTarget { GateTarget(ticket: ticket, gate: "g1", kind: "plan") }

    private func key(_ k: String, repeating: Bool = false) -> KeyInput {
        guard case .one(let s)? = KeySequence.parse(k)?.first else { fatalError(k) }
        return KeyInput(s, repeating: repeating)
    }

    private func prompt(_ accepts: KeyPrompt.Accepts = .yOrReturn, _ body: KeyPrompt.Body = .none) -> KeyPrompt {
        KeyPrompt(ticket, question: "Do it?", verb: "Do", accepts: accepts, body: body, stillValid: { _ in told.still },
                  onQuery: { told.queries.append($0) }, answer: { told.replies.append($1) })
    }

    // MARK: Yes

    @Test func aDestructivePromptTakesYAlone() {
        let deleted = KeyPrompt.destroy(ticket, question: "Delete LUNA-1?", verb: "Delete", as: nil, stillValid: { _ in true }, answer: { _ in })
        for var p in [deleted, prompt(.yOnly)] {
            for other in ["enter", "Y", "q", "d", "space", "ctrl+y"] { #expect(p.take(key(other)) == .stay, "\(other)") }
            #expect(p.take(key("y", repeating: true)) == .stay, "a y still held from before")
            #expect(p.take(KeyInput(KeyStroke("y"), option: true)) == .stay)
            #expect(p.take(key("n")) == .cancelled)
            #expect(p.take(key("esc")) == .cancelled)
            #expect(p.take(key("y")) == .answered(.yes))
        }
        #expect(deleted.tone == .red)
        #expect(prompt(.yOnly).tone == .plain, "approving a base image: y alone, and nothing red")
    }

    @Test func aGateTakesYOrReturnAndSeveralYAloneWhateverTheCount() {
        var one = KeyPrompt.approve(gate, question: "Approve?", as: nil, stillValid: { _ in true }, answer: { _ in })
        #expect(one.take(key("y")) == .answered(.yes) && one.take(key("enter")) == .answered(.yes))
        #expect(one.take(key("enter", repeating: true)) == .stay && one.take(key("a")) == .stay)
        for gates in [[gate], [gate, gate]] {
            var all = KeyPrompt.approveAll(gates, question: "Approve all?", as: nil, stillValid: { _ in true }, answer: { _ in })
            #expect(all.take(key("enter")) == .stay)
            #expect(all.take(key("y")) == .answered(.yes))
        }
    }

    @Test func aPromptOpenedOnNothingAnswersNothing() {
        var p = KeyPrompt.approveAll([], question: "?", as: nil, stillValid: { _ in true }, answer: { _ in })
        #expect(p.take(key("y")) == .stay)
        #expect(p.problem == "Nothing to answer for")
    }

    @Test func commandAndTabAreTheWindows() {
        for var p in [prompt(), prompt(.yOnly), prompt(.yOrReturn, .text(.init(hint: ""))), prompt(.yOrReturn, .pick(.init(options: [])))] {
            for k in ["cmd+w", "tab", "shift+tab"] { #expect(p.take(key(k)) == .pass) }
        }
    }

    // MARK: Words

    @Test func wordsAreNeededWhereItSaysSoAndItSaysWhy() {
        var p = prompt(.yOrReturn, .text(.init(hint: "Why", needed: "Say why it goes back")))
        p.text = "  "
        #expect(p.take(key("y")) == .stay && p.problem == nil, "letters are typed, not answers")
        #expect(p.take(key("enter")) == .stay)
        #expect(p.problem == "Say why it goes back")
        p.text = " too big "
        #expect(p.problem == nil)
        #expect(p.take(key("enter")) == .answered(.text("too big")))
        var optional = prompt(.yOrReturn, .text(.init(hint: "Guidance, if any")))
        #expect(optional.take(key("enter")) == .answered(.text("")))
        #expect(optional.take(key("esc")) == .cancelled)
    }

    // MARK: A list

    private let reasons = ["duplicate", "rejected", "no_answer"].map { KeyPrompt.Option(id: $0, title: $0) }

    @Test func aListAnswersWithTheRowUnderTheCursorOrItsDigit() {
        var p = prompt(.yOrReturn, .pick(.init(options: reasons)))
        for k in ["j", "down", "k"] { #expect(p.take(key(k)) == .stay) }
        #expect(p.take(key("enter")) == .answered(.pick("rejected")))
        #expect(p.take(key("3")) == .answered(.pick("no_answer")))
        #expect(p.take(key("4")) == .stay)
        _ = p.take(key("pagedown"))
        #expect(p.take(key("enter")) == .answered(.pick("no_answer")), "it stops at the last")
        #expect(p.take(key("n")) == .stay && p.take(key("esc")) == .cancelled)
    }

    @Test func aListsOwnKeysAnswerAndItsOthersAreInert() {
        // A spent design budget: y fresh, o off, ↩ nothing.
        var budget = prompt(.yOnly, .pick(.init(options: [.init(id: "fresh", title: "a fresh budget", key: "y"), .init(id: "off", title: "design off", key: "o")])))
        #expect(budget.take(key("enter")) == .stay && budget.take(key("1")) == .stay)
        #expect(budget.take(key("o")) == .answered(.pick("off")))
        #expect(budget.take(key("y")) == .answered(.pick("fresh")))
        #expect(budget.declines && budget.take(key("n")) == .cancelled, "n says no, and its button says n")
        // Slack's dismiss: n is an answer there, ↩ the row under the cursor.
        let dismissal = prompt(.yOrReturn, .pick(.init(options: [.init(id: "none", title: "no reason", key: "s"), .init(id: "no_reply", title: "no reply needed", key: "n")])))
        var dismiss = dismissal
        #expect(dismiss.take(key("enter")) == .answered(.pick("none")))
        #expect(dismiss.take(key("n")) == .answered(.pick("no_reply")))
        dismiss = dismissal
        #expect(dismiss.take(key("s", repeating: true)) == .stay)
    }

    @Test func anOffRowSaysWhy() {
        var p = prompt(.yOrReturn, .pick(.init(options: [.init(id: "codex", title: "Codex", off: "not signed in"), .init(id: "claude", title: "Claude")])))
        #expect(p.take(key("enter")) == .stay)
        #expect(p.problem == "not signed in")
        #expect(p.take(key("j")) == .stay && p.problem == nil)
        #expect(p.take(key("enter")) == .answered(.pick("claude")))
        #expect(p.take(key("1")) == .stay && p.problem == "not signed in")
    }

    @Test func aFilteredListNarrowsAndItsLettersAreTyped() {
        let repos = ["acme/luna-notch", "acme/luna-tui", "acme/site"].map { KeyPrompt.Option(id: $0, title: $0) }
        var p = prompt(.yOrReturn, .pick(.init(options: repos, search: .filter("Repository"))))
        #expect(p.hasField)
        p.text = "LUNA"
        #expect(p.shownOptions.map(\.id) == ["acme/luna-notch", "acme/luna-tui"])
        for k in ["down", "j", "1"] { #expect(p.take(key(k)) == .stay) }
        #expect(p.take(key("enter")) == .answered(.pick("acme/luna-tui")))
        p.text = "nope"
        #expect(p.take(key("enter")) == .stay && p.problem == "Nothing to pick")
        #expect(told.queries.isEmpty, "a filter asks nobody")
    }

    /// Jira's search: the surface hears each query and hands in what it found.
    @Test func aLiveListAsksAndTakesWhatIsOffered() {
        var p = prompt(.yOrReturn, .pick(.init(options: [.init(id: "new", title: "New issue")], search: .asks("Jira issue"))))
        p.text = "rung"
        #expect(told.queries == ["rung"])
        p.offer([.init(id: "new", title: "New issue"), .init(id: "PLAT-1", title: "The rung")], status: "1 found")
        _ = p.take(key("down"))
        #expect(p.take(key("enter")) == .answered(.pick("PLAT-1")))
        p.offer([.init(id: "PLAT-1", title: "The rung")], status: nil)
        #expect(p.take(key("enter")) == .answered(.pick("PLAT-1")), "the cursor stays on its row, not its place")
        p.offer([.init(id: "PLAT-9", title: "Other")], status: "Offline")
        guard case .pick(let pick) = p.body else { return }
        #expect(pick.cursor == 0 && pick.status == "Offline")
    }

    // MARK: Rows

    @Test func rowsTickAndAtLeastOneIsNeededWhereItSaysSo() {
        let criteria = ["c1", "c2"].map { KeyPrompt.Row(id: $0, title: $0) }
        var p = prompt(.yOrReturn, .rows(.init(rows: criteria, needed: "Tick at least one with space")))
        #expect(p.take(key("enter")) == .stay && p.problem == "Tick at least one with space")
        _ = p.take(key("j")); _ = p.take(key("space"))
        #expect(p.take(key("enter")) == .answered(.rows(["c1": "off", "c2": "on"])))
        #expect(KeyPrompt.Reply.rows(["c1": "off", "c2": "on"]).ticked == ["c2"])
        _ = p.take(key("a"))
        #expect(p.take(key("enter")) == .answered(.rows(["c1": "on", "c2": "on"])))
        _ = p.take(key("a"))
        #expect(p.take(key("enter")) == .stay, "a again unticks all")
    }

    /// The triage record: each row one of its values.
    @Test func rowsCycleTheirValues() {
        let values = ["low", "mid", "high"].map { KeyPrompt.Option(id: $0, title: $0) }
        var p = prompt(.yOrReturn, .rows(.init(rows: [.init(id: "risk", title: "Risk", values: values, chosen: 1), .init(id: "size", title: "Size", values: values)])))
        _ = p.take(key("l")); _ = p.take(key("right"))
        _ = p.take(key("down")); _ = p.take(key("h"))
        #expect(p.take(key("enter")) == .answered(.rows(["risk": "low", "size": "high"])), "round both ends")
        #expect(p.take(key("a")) == .stay)
        #expect(p.take(key("enter")) == .answered(.rows(["risk": "low", "size": "high"])), "a ticks; a row of values has none")
    }

    // MARK: What it was opened on

    @Test func itAnswersWithItsOwnTargetAndOnlyWhileItHolds() {
        let merge = PullTarget(repo: "acme/luna", number: 3, head: "abc")
        @MainActor final class Live { var pull: PullTarget; var got: [PullTarget] = []; init(_ p: PullTarget) { pull = p } }
        let live = Live(merge)
        let p = KeyPrompt.destroy(merge, question: "Merge?", verb: "Merge", as: nil, stillValid: { $0 == live.pull }, answer: { live.got.append($0) })
        #expect(p.send(.yes) == nil)
        #expect(live.got == [merge])
        live.pull = PullTarget(repo: "acme/luna", number: 3, head: "def")
        #expect(p.send(.yes) == "acme/luna #3 moved on; nothing was sent", "the head moved")
        #expect(live.got == [merge])
        #expect(p.payload == AnyHashable(merge))
    }

    /// Several at once: the ones that still hold are sent, and it says how many didn't.
    @Test func aBulkAnswersForTheOnesThatStillHold() {
        @MainActor final class Live { var gone: Set<Int> = []; var got: [[Int]] = [] }
        let live = Live()
        let pulls = (1...3).map { PullTarget(repo: "acme/luna", number: $0, head: "h") }
        let p = KeyPrompt.destroyAll(pulls, question: "Close 3 pull requests?", verb: "Close", as: "HigorAlves",
                                     stillValid: { !live.gone.contains($0.number) }, answer: { live.got.append($0.map(\.number)) })
        #expect(p.accepts == .yOnly && p.send(.yes) == nil)
        live.gone = [2]
        #expect(p.send(.yes) == "1 of 3 pull requests moved on; the other 2 were sent")
        live.gone = [1, 2]
        #expect(p.send(.yes) == "2 of 3 pull requests moved on; the other one was sent")
        live.gone = [1, 2, 3]
        #expect(p.send(.yes) == "3 pull requests moved on; nothing was sent")
        #expect(live.got == [[1, 2, 3], [1, 3], [3]])
    }

    /// What is sent says as whom.
    @Test func aPromptSaysAsWhom() {
        let p = KeyPrompt.approve(gate, question: "Approve?", facts: [.init(label: "Plan", value: "3 steps")], as: "HigorAlves", stillValid: { _ in true }, answer: { _ in })
        #expect(p.facts == [.init(label: "Plan", value: "3 steps"), .init(label: "As", value: "HigorAlves")])
        #expect(KeyPrompt.approve(gate, question: "Approve?", as: nil, stillValid: { _ in true }, answer: { _ in }).facts.isEmpty)
    }

    @Test func everyTargetCarriesWhatItActsOn() {
        #expect(ticket != TicketTarget(id: "t1", name: "LUNA-1", seq: 8))
        #expect(gate != GateTarget(ticket: ticket, gate: "g2", kind: "plan"))
        #expect(RunTarget(ticket: ticket, run: "r1", stage: "build") != RunTarget(ticket: ticket, run: "r2", stage: "build"))
        #expect(EscalationTarget(ticket: ticket, escalation: "e1") != EscalationTarget(ticket: ticket, escalation: "e2"))
        #expect(TicketTarget.named([ticket, TicketTarget(id: "t2", name: "LUNA-2", seq: 1)]) == "2 tickets")
        #expect(TicketTarget.named([ticket]) == "LUNA-1")
        #expect(PullTarget.named([PullTarget(repo: "a/b", number: 1, head: "x"), PullTarget(repo: "a/b", number: 2, head: "y")]) == "2 pull requests")
    }

    @Test func aRiskSaysWhichPromptsMayAnswerForIt() {
        #expect(KeyRisk.destructive.accepts(prompt(.yOnly)))
        #expect(!KeyRisk.destructive.accepts(prompt(.yOrReturn)), "↩ could answer it")
        #expect(KeyRisk.confirm.accepts(prompt()) && KeyRisk.confirm.accepts(prompt(.yOnly)))
    }

    @Test func twoPromptsOnTheSameTargetAreTwo() {
        #expect(prompt() != prompt())
        let p = prompt(); var q = p
        #expect(p == q)
        q.problem = "x"
        #expect(p != q)
    }
}
