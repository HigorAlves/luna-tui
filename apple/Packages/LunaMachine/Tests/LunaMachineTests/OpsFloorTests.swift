import Foundation
import Testing
@testable import LunaMachine

@Suite struct OpsFloorTests {
    private let metrics = #"""
    {"since":"2026-11-24T00:00:00Z","until":"x","tasks":{"created":9,"closed":7,"open":4,"waitingOnYou":2,"running":1,"queued":1},
     "byRepo":[{"repo":"/w/shop","tasks":{"created":1,"closed":5,"open":2,"waitingOnYou":1,"running":0,"queued":0},"escalationRate":0.2,"firstPassVerifying":0.83,"costUsd":4.5},{"repo":null,"tasks":{"created":1,"closed":2,"open":1,"waitingOnYou":0,"running":0,"queued":0},"escalationRate":null,"firstPassVerifying":null,"costUsd":0}],
     "byEngine":[{"engine":"claude:opus","stageRuns":12,"firstPassRate":0.9,"escalations":1,"rateLimited":0,"meanTurns":14.2,"costUsd":8},{"engine":null,"stageRuns":3,"firstPassRate":null,"escalations":0,"rateLimited":0,"meanTurns":null,"costUsd":0}],
     "cycleTimeMs":{"task":{"median":5400000,"p90":14400000},"perStage":{"plan":{"median":60000,"p90":120000,"runs":4}}},
     "gates":{"withinSla":0.75,"answered":8,"waitMs":{"awaiting_plan":{"median":600000,"p90":1}}},
     "firstPassRate":{"verifying":0.8,"ci_watch":0.5,"implementing":null},"escalations":{"rate":0.1,"topReasons":[{"reason":"over\nbudget","count":2}]},
     "retries":{"perTask":{"median":1,"p90":3}},"cost":{"totalUsd":12.5,"perTaskUsd":{"median":1.5,"p90":4},"byStage":{"plan":2,"build":9}},
     "queue":{"depth":1,"slots":{"max":3,"active":1},"utilisation":0.4}}
    """#

    @Test func theNumbersRead() throws {
        let m: OpsMetrics = try opsRead(metrics)
        #expect(m.closed == 7 && m.open == 4 && m.waitingOnYou == 2 && m.costUsd == 12.5 && m.escalationRate == 0.1)
        #expect(m.cycle.median == 5_400_000 && m.gatesWithinSla == 0.75 && m.reasons == ["2× over budget"])
        #expect(m.stages.map(\.name) == ["build", "plan"] && m.stages[1].runs == 4 && m.stages[0].costUsd == 9)
        let bare: OpsMetrics = try opsRead(#"{"since":"x","until":"y"}"#)
        #expect(bare.closed == 0 && bare.byEngine == nil && bare.cycle.median == nil)
    }

    @Test func theTableIsBothWindowsSideBySide() throws {
        let m: OpsMetrics = try opsRead(metrics)
        let rows = OpsMetrics.table(week: m, month: nil)
        #expect(rows.first == OpsMetrics.TableRow(label: "Tickets closed", week: "7", month: "–"))
        #expect(rows.contains(.init(label: "Cycle time, median / p90", week: "1.5 h / 4 h", month: "–")))
        #expect(rows.contains(.init(label: "Gates answered · in time", week: "8 · 75%", month: "–")))
        #expect(rows.contains(.init(label: "Plan gate, median wait", week: "10 m", month: "–")))
        #expect(rows.contains(.init(label: "Why they escalated", week: "2× over budget", month: "–")))
    }

    /// Every repository with numbers, then the ones the machine only knows: all can be picked.
    @Test func theRepositoriesAreTheOnesWithNumbersThenTheOnesItOnlyKnows() throws {
        let m: OpsMetrics = try opsRead(metrics)
        let health: [RepoHealth] = try opsRead(#"[{"repo":"/w/shop","image":{"inUse":"x"},"graph":{"on":false}},{"repo":"/w/fresh","image":{"inUse":"x","pendingBase":"ghcr.io/acme/base:1"},"graph":{"on":true,"commit":"abcdef0123","behind":3,"building":true}}]"#)
        let rows = OpsFloorRepo.rows(m.byRepo ?? [], health)
        #expect(rows.map(\.name) == ["shop", "No repository", "fresh"])
        #expect(rows[2].metrics == nil && rows[2].waits == "base image waits for you" && rows[0].waits == nil)
        #expect(OpsFloorRepo.step(rows, from: nil, by: 1) == rows[0].id && OpsFloorRepo.step(rows, from: rows[2].id, by: 1) == nil)
        #expect(OpsFloorRepo.step(rows, from: nil, by: -1) == rows[2].id && OpsFloorRepo.step(rows, from: rows[0].id, by: -1) == nil)
        #expect(OpsFloorRepo.step(rows, from: "gone", by: 1) == rows[0].id)
        #expect(health[1].graphLine(age: { _ in "2 d" }) == "abcdef0 · 3 behind · building")
        #expect(health[0].graphLine(age: { _ in "2 d" }) == "Off")
    }

    @Test func aBaseToApproveNamesItsRepositoryAndWhatItWouldBe() throws {
        let health: [RepoHealth] = try opsRead(#"""
        [{"repo":"acme/app","image":{"inUse":"x","base":null,"builtAt":null,"lastFailure":"no\nspace","pendingDockerfile":{"path":".devcontainer/Dockerfile","key":"dockerfile=sha256:0123456789abcdef0123","changed":true}},"graph":{"on":false},"notes":["n"],"bounds":["b"]},
         {"repo":"acme/api","image":{"inUse":"own:1","base":"ghcr.io/acme/base:1","builtAt":"x","pendingBase":"ghcr.io/acme/base:2"},"graph":{"on":false}},
         {"repo":"acme/none","image":{"inUse":"x"},"graph":{"on":false}}]
        """#)
        let docker = try #require(health[0].pending), base = try #require(health[1].pending)
        #expect(docker.key == "dockerfile=sha256:0123456789abcdef0123" && docker.label == ".devcontainer/Dockerfile sha256:0123456789ab" && docker.changed)
        #expect(docker.warning == "Its build runs with network access")
        #expect(base.key == "ghcr.io/acme/base:2" && base.label == base.key && base.warning == "It runs with the stage's credential")
        #expect(health[2].pending == nil)
        #expect(health[0].imageLine(age: { _ in "2 d" }) == "The Harness's · build failed: no space")
        #expect(health[1].imageLine(age: { _ in "2 d" }) == "Own, on ghcr.io/acme/base:1 · built 2 d ago")
    }

    @Test func enginesWithRunsComeFirstThenTheOnesWithASpendOrACap() throws {
        let m: OpsMetrics = try opsRead(metrics)
        let engines: [OpsEngine] = try opsRead(#"""
        [{"id":"claude:opus","available":true,"spentThisMonthUsd":16,"budgetUsd":20,"auth":"subscription"},{"id":"codex:sol","available":false,"reason":"not signed in","spentThisMonthUsd":0,"budgetUsd":null},
         {"id":"openai:sol","available":true,"spentThisMonthUsd":5,"budgetUsd":5}]
        """#)
        let rows = OpsEngineRow.rows(m.byEngine, engines)
        #expect(rows.map(\.name) == ["claude:opus", "No engine", "codex:sol", "openai:sol"])
        #expect(rows.map(\.month) == ["$16.00 of $20.00", nil, "$0.00, no cap", "$5.00 of $5.00"])
        #expect(rows[0].fraction == 0.8 && rows[3].atCap && !rows[0].atCap)
        #expect(rows[2].off == "not signed in")
    }

    @Test func thePoolSaysWhatIsHeldAndItsLimits() throws {
        let h: OpsHealth = try opsRead(#"{"ok":false,"problems":["no GitHub token"],"slots":{"max":3,"active":2,"draining":true,"latched":[{"owner":"claude","until":"2026-12-01T10:00:00Z"}]},"notInForce":["bash_sandbox"]}"#)
        #expect(h.pool?.line == "2 of 3 slots in use · taking no new work" && h.pool?.latched.first?.owner == "claude" && h.problems == ["no GitHub token"] && h.notInForce == ["bash_sandbox"])
        #expect(try opsRead(#"{"ok":true}"#, as: OpsHealth.self).pool == nil)
    }
}

@Suite struct OpsRepoToolTests {
    @Test func aCheckAndAProofRead() throws {
        let check: ConfigCheck = try opsRead(#"{"ok":false,"problems":["engines.plan: unknown"],"warnings":["w"],"unknownKeys":["verfy.e2e"]}"#)
        #expect(check.lines.map(\.text) == ["engines.plan: unknown", "w", "verfy.e2e is not a key the Harness reads"])
        let running: ConfigProof = try opsRead(#"{"id":"p1","repoPath":"/w/shop","startedAt":"x","state":"running"}"#)
        #expect(running.isRunning && running.summary == "Proving in a throwaway clone…")
        let done: ConfigProof = try opsRead(#"""
        {"id":"p1","state":"done","check":{"ok":true,"problems":[],"warnings":[],"unknownKeys":[]},
         "proof":{"proof":[{"name":"test","cmd":"pnpm test","ok":true,"tail":""},{"name":"lint","cmd":"pnpm lint","ok":false,"tail":"boom"}],"app":{"ok":false,"seconds":12,"reason":"no port","refused":[]},"refused":["npm.acme:443"]},"suggestedAllow":["npm.acme"]}
        """#)
        #expect(done.summary == "1 of 2 checks passed · the app didn't start" && done.checks.map(\.ok) == [true, false] && done.suggestedAllow == ["npm.acme"])
        let failed: ConfigProof = try opsRead(#"{"id":"p1","state":"failed","error":"no luna.yaml"}"#)
        #expect(!failed.isRunning && failed.summary == "no luna.yaml")
    }

    @Test func proposalsSayWhatWouldChange() throws {
        let p: ConfigProposal = try opsRead(#"{"changes":[{"pack":"plan","engine":{"from":"claude:opus","to":"codex:sol"},"effort":{"from":"high","to":null},"why":"cheaper"}],"taskId":"t1","skipped":[{"pack":"build","reason":"mixed engines"}]}"#)
        #expect(p.lines == ["Plan: claude:opus to codex:sol · cheaper"] && p.taskId == "t1" && p.skipped == ["Build: mixed engines"])
        #expect(try opsRead(#"{"changes":[],"taskId":null}"#, as: ConfigProposal.self).lines.isEmpty)
    }
}

@Suite struct OpsDesignTests {
    private let spec = #"{"kind":"spec","ref":{"refs":[]},"spec":{"frames":[{"id":"1:2","name":"Home","viewport":{"width":390,"height":844},"states":[{"state":"default","nodeId":"1:3","suggestion":null},{"state":"empty","nodeId":null,"suggestion":{"note":"a list"}},{"state":"error","nodeId":null,"suggestion":null}]}],"tokens":{"color":[{"name":"ink","value":"111"}],"type":[],"spacing":[],"radius":[]},"components":[{"name":"Button"}],"a11yNotes":[{"frame":"Home","note":"label it"}],"missing":["hover"]}}"#
    private let audit = #"{"kind":"audit","target":"staging","level":"AA","mode":"gate","findings":[{"severity":"nit","title":"n"},{"severity":"blocker","title":"b","body":"why","suggested_fix":"do"}],"notes":["cut short"]}"#

    @Test func aReportIsSectionsInItsOrder() throws {
        let s: DesignReport = try opsRead(spec), a: DesignReport = try opsRead(audit)
        #expect(s.title == "Design spec · 1 frame" && a.title == "Accessibility audit of staging · WCAG 2.2 AA, gate")
        #expect(s.sections.map(\.title) == ["Home (1:2) 390 × 844", "Color tokens", "Components", "Accessibility notes", "Missing"])
        #expect(s.sections[0].lines.map(\.text) == ["default: designed", "empty: not in the file; a suggestion: a list", "error: not in the file"])
        #expect(a.sections.map(\.title) == ["Blocker", "Nit", "Notes"])
        #expect(a.sections[0].lines.first?.detail == "why\nFix: do")
        #expect(throws: (any Error).self) { try opsRead(#"{"kind":"poem"}"#, as: DesignReport.self) }
    }

    @Test func theTicketMadeOfItSaysWhereItCameFrom() throws {
        let s: DesignReport = try opsRead(spec), a: DesignReport = try opsRead(audit)
        #expect(s.ticket(link: "https://figma.com/x").title == "Build Home from the design")
        #expect(s.ticket(link: "https://figma.com/x").description == "Build this from the design: https://figma.com/x\n\nFrames:\n- Home (1:2)\n")
        #expect(a.ticket(link: nil).title == "Fix accessibility of staging")
        #expect(a.ticket(link: nil).description == "Fix what the accessibility audit of staging found (WCAG 2.2 AA, gate).\n\nFindings:\n- [nit] n\n- [blocker] b\n  why\n  Fix: do\n")
    }
}

@Suite struct OpsJobTests {
    @Test func aJobsRouteIsItsKinds() {
        #expect(MachineJob.Kind.designSpec.route == MachinePath("design", "spec") && MachineJob.Kind.economyImport.route == MachinePath("economy", "import"))
        #expect(MachineJob.Kind.accessReview.route == MachinePath("compliance", "access", "run") && MachineJob.Kind.unknown.route == nil)
        #expect(MachineJob.Kind.releaseNotes.title == "Release notes" && MachineJob.Kind.designAudit.title == "Accessibility audit")
    }
}

@Suite struct OpsLogTests {
    private func line(_ n: Int, _ text: String = "x") -> RunLogLine { try! opsRead(#"{"n":\#(n),"at":null,"text":"\#(text)"}"#) }

    @Test func eventsReadAndOthersAreLeftOut() {
        #expect(RunLogEvent.read(.init(event: "line", data: #"{"n":4,"at":null,"text":"a"}"#, id: "4")) == .line(line(4, "a")))
        #expect(RunLogEvent.read(.init(event: "end", data: "{}")) == .end && RunLogEvent.read(.init(event: "ping", data: "{}")) == .ping)
        #expect(RunLogEvent.read(.init(event: "line", data: "nonsense")) == .other)
    }

    @Test func aLineIsKeptOnceInItsPlaceAndTheOldestLeaveAtTheCap() {
        var log = RunLogBuffer(cap: 3)
        log.add([line(1), line(2)])
        log.add([line(2), line(1)])
        #expect(log.lines.map(\.n) == [1, 2] && log.last == 2 && log.dropped == 0)
        log.add([line(3), line(4)])
        #expect(log.lines.map(\.n) == [2, 3, 4] && log.dropped == 1)
        log.add([line(1)])
        #expect(log.lines.map(\.n) == [2, 3, 4], "one that left doesn't come back")
    }

    @Test func aFindWalksItsMatchesAndWraps() {
        var log = RunLogBuffer(cap: 100)
        log.add([line(1, "error one"), line(2, "fine"), line(3, "ERROR two")])
        #expect(log.matches("error") == [1, 3] && log.matches(" ").isEmpty)
        #expect(RunLogBuffer.step([1, 3], from: nil, by: 1) == 1 && RunLogBuffer.step([1, 3], from: 3, by: 1) == 1)
        #expect(RunLogBuffer.step([1, 3], from: 1, by: -1) == 3 && RunLogBuffer.step([], from: 1, by: 1) == nil)
        #expect(log.text == "error one\nfine\nERROR two")
        log.add([line(4, "a\\u001b[31mred")])
        #expect(log.lines.last?.drawn == "ared")
    }
}
