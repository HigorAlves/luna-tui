import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Pulls' keys while the Luna machine reads GitHub: luna-tui's, through the registry.
struct PullKeysTests {
    private static let pick = PullKeys.Facts(off: [:])

    @Test func theTableHolds() {
        var facts = [Self.pick, PullKeys.Facts(off: nil, hasRows: false)]
        facts.append(.init(off: Dictionary(uniqueKeysWithValues: GitAction.menu.map { ($0, "why") }), cloneOff: "already checked out", filtered: true, refreshing: true, hasAll: false))
        #expect(KeyAudit.problems(PullKeys.self, facts: facts) == [])
        #expect(KeyAudit.problems(composed: [PullKeys.rows(Self.pick), KeyShell.rows(.init(), part: 1)]) == [])
    }

    private func press(_ key: String, _ facts: PullKeys.Facts = pick) -> KeyMatch {
        let table = KeyTable([PullKeys.rows(facts), KeyShell.rows(.init(), part: 1)])
        let stroke = KeySequence.parse(key)!.first!.stroke
        return table.resolve(KeyInput(stroke))
    }

    private func action(_ key: String, _ facts: PullKeys.Facts = pick) -> PullKeys.Action? {
        if case .run(let row) = press(key, facts) { PullKeys.action(of: row.id) } else { nil }
    }

    @Test func eachKeyIsThePlans() {
        let does: [String: PullKeys.Action] = ["m": .merge, "c": .fixCI, "v": .review, "t": .threads, "X": .close, "o": .open, "C": .clone,
                                               "f": .filter, "F": .everyRepo, "R": .refresh, "1": .split, "6": .split, "7": .allRepos,
                                               "j": .down, "k": .up, "h": .previousSplit, "l": .nextSplit, "G": .last, "/": .find]
        var facts = Self.pick
        facts.filtered = true
        for (key, wanted) in does { #expect(action(key, facts) == wanted, "\(key)") }
        #expect(press("enter") == .none, "↩ does nothing here")
        #expect(press("8") == .none && press("M") == .none && press("r") == .none)
    }

    @Test func mergeAndCloseAskAndOnlyYAnswersThem() {
        let risk = { (a: PullKeys.Action) in PullKeys.bindings.first { $0.action == a }?.risk }
        #expect(risk(.merge) == .destructive && risk(.close) == .destructive && risk(.clone) == .confirm)
    }

    @Test func aKeyThatIsOffSaysWhyInTheMachinesWords() {
        var facts = Self.pick
        facts.off = [.merge: "a check is red"]
        guard case .off(_, "a check is red") = press("m", facts) else { Issue.record("m ran"); return }
        guard case .off(_, "no pull request is picked") = press("v", .init(off: nil)) else { Issue.record("v ran"); return }
        guard case .off(_, "no repository is picked") = press("F") else { Issue.record("F ran"); return }
        facts.cloneOff = "already checked out"
        guard case .off(_, "already checked out") = press("C", facts) else { Issue.record("C ran"); return }
        facts.hasAll = false
        guard case .off = press("7", facts) else { Issue.record("7 ran"); return }
    }

    @Test func theKeycapsAreTheKeysAsTyped() {
        #expect(GitAction.menu.map { PullKeys.keycap($0) } == ["c", "t", "v", "m", "X", "o"])
        #expect(PullKeys.keys(.split) == "1–6" && PullKeys.keys(.refresh) == "R")
    }

    @Test func theSplitsAreTheSidebarsSevenAndWalkRound() {
        #expect(PullKeys.views == [.split(.reviewRequested), .split(.updatedSinceReview), .split(.readyToMerge), .split(.ciFailed), .split(.ciRunning), .split(.changesRequested), .split(.mine), .allRepos])
        // The digits count the rows as they are drawn.
        #expect(GitSplit.allCases.map(GitView.split) + [.allRepos] == PullKeys.views)
        #expect(PullKeys.step(from: .needsYou, by: 1, hasAll: true) == .split(.reviewRequested))
        #expect(PullKeys.step(from: .needsYou, by: -1, hasAll: true) == .allRepos)
        #expect(PullKeys.step(from: .allRepos, by: 1, hasAll: true) == .split(.reviewRequested))
        #expect(PullKeys.step(from: .split(.mine), by: 1, hasAll: false) == .split(.reviewRequested))
    }
}
