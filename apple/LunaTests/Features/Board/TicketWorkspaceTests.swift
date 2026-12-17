import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A ticket's page at work: what it reads and when, what it shows, and what its bar offers.
@MainActor
struct TicketWorkspaceTests {
    private let gate: [String: WireValue] = ["state": "awaiting_approval", "column": "Plan", "waitingOnYou": true,
                                             "gate": ["id": "g1", "state": "awaiting_approval", "requested": ["brief": "Do it."]],
                                             "actions": [TicketJSON.action("approve"), TicketJSON.action("request_changes"), TicketJSON.action("reject"), TicketJSON.action("stop", "Nothing is running.")]]

    private func rig(_ ticket: [String: WireValue]) async throws -> (MachineBoardRig, TicketWorkspace) {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(ticket)])
        try await rig.live()
        detail(rig, ticket)
        rig.machine.answer("GET /packs", 200, "[]")
        rig.machine.answer("GET /engines", 200, "[]")
        let store = rig.store
        return (rig, TicketWorkspace(id: TicketJSON.id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }, approver: { nil })))
    }

    private func detail(_ rig: MachineBoardRig, _ ticket: [String: WireValue]) {
        rig.machine.answer("GET \(rig.path)", 200, TicketJSON.text(["task": TicketJSON.wire(ticket), "runs": [], "gates": [], "artifacts": [], "events": []]))
    }

    @Test func itIsReadOnceForEachVersionAndNeverByATimer() async throws {
        let (rig, workspace) = try await rig(gate)
        workspace.load()
        workspace.load()
        await eventually("read") { workspace.detail != nil }
        await eventually("settled") { rig.machine.count("GET /engines") == 1 }
        workspace.load()
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.machine.count("GET \(rig.path)") == 1)
        detail(rig, gate.merging(["seq": 130]) { $1 })
        rig.says(gate, seq: 130)
        workspace.load()
        await eventually("read again") { workspace.detail?.task.seq == 130 }
        #expect(rig.machine.count("GET \(rig.path)") == 2)
    }

    @Test func downNothingIsRead() async throws {
        let (rig, workspace) = try await rig(gate)
        rig.down()
        workspace.load()
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.machine.count("GET \(rig.path)") == 0 && workspace.ticket?.title == "Resume sessions")
    }

    @Test func itOpensOnWhatItAsksAndAPickedSectionHolds() async throws {
        let (rig, workspace) = try await rig(gate)
        #expect(workspace.section == .review && workspace.status.waits && workspace.status.text == "Approve the plan?")
        workspace.pick(.activity)
        #expect(workspace.section == .activity)
        // Answered: Review is gone and the page opens on Detail; a picked section the ticket still has stays.
        workspace.pick(.review)
        rig.says(["state": "implementing", "column": "Build", "running": true], seq: 140)
        #expect(workspace.section == .detail && !workspace.status.waits)
    }

    @Test func theBarOffersTheGatesOwnKeysTheHeaviestLast() async throws {
        let (rig, _) = try await rig(gate)
        let store = rig.store
        let runs = RunController(store: { store }, sessions: AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, held: HookServer.HeldRequests()),
                                catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "mac-1")
        let facts = TicketKeyFacts.of(rig.task, workspace: nil, board: rig.store.board, runs: runs, onBoard: false)
        let source = KeySource([.surface(TicketGateKeys.self, facts: { facts }, run: { _, _ in }, prompt: { _ in nil })])
        let shown = TicketBar.shown(source.table.rows, part: 0)
        #expect(shown.last?.id == source.table.rows.first { TicketGateKeys.action(of: $0.id, part: $0.id.part) == .approve }?.id)
        #expect(shown.count <= 3 && shown.allSatisfy(\.isOn))
    }

    /// tab walks what it points to, round the end; ↩ opens the one picked; another section lets it go.
    @Test func theReferencesAreWalked() async throws {
        let other = "0f8c1d1e-0000-4000-8000-000000000015"
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["related": [.string(other)], "links": ["Design": "https://figma.com/f/1"]]), TicketJSON.wire(["id": .string(other), "title": "Second", "number": 15])])
        try await rig.live()
        let store = rig.store
        let workspace = TicketWorkspace(id: TicketJSON.id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }, approver: { nil }))
        #expect(workspace.references.map(\.title) == ["figma.com/f/1", "LUNA-15"] && workspace.reference == nil)
        workspace.nextReference()
        #expect(workspace.reference?.url?.host() == "figma.com")
        workspace.nextReference()
        #expect(workspace.reference?.ticket == other)
        workspace.nextReference()
        #expect(workspace.reference?.title == "figma.com/f/1")
        workspace.pick(.activity)
        #expect(workspace.reference == nil)
        workspace.foldsReferences = true
        workspace.nextReference()
        #expect(!workspace.foldsReferences, "walked, they are shown")
    }

    private func evidence(_ rig: MachineBoardRig) throws -> TicketArtifact {
        rig.machine.answer("GET \(rig.path)/artifacts/a1", 200, "png")
        return try (["id": "a1", "kind": "screenshot", "label": "Home", "name": "home.png"] as WireValue).decoded()
    }

    /// A ticket's evidence stays on this Mac as long as the ticket is open, its owner's alone.
    @Test func evidenceOpenedGoesAsTheTicketCloses() async throws {
        let (rig, workspace) = try await rig(gate)
        let root = FileManager.default.temporaryDirectory.appending(path: "evidence-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TicketArtifacts(root: root)
        var opened: [URL] = []
        await files.open(try evidence(rig), of: workspace, refuse: { Issue.record("\($0)") }) { opened.append($0) }
        let file = try #require(opened.first)
        #expect(try Data(contentsOf: file) == Data("png".utf8) && file.path.hasPrefix(root.path))
        #expect(try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
        // Another ticket's stays.
        let other = root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        files.clear(ticket: workspace.id)
        #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: other.path))
        // At launch all of it goes.
        files.clear()
        #expect(!FileManager.default.fileExists(atPath: root.path))
        files.clear()
    }

    /// Closed while it was read: nothing is written, or opened, after.
    @Test func evidenceThatComesAfterTheTicketClosedIsNotKept() async throws {
        let (rig, workspace) = try await rig(gate)
        let root = FileManager.default.temporaryDirectory.appending(path: "evidence-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TicketArtifacts(root: root)
        let artifact = try evidence(rig)
        rig.machine.hold("GET \(rig.path)/artifacts/a1")
        var opened = 0
        async let reading: Void = files.open(artifact, of: workspace, refuse: { _ in }) { _ in opened += 1 }
        await eventually("asked") { rig.machine.count("GET \(rig.path)/artifacts/a1") == 1 }
        workspace.close()
        rig.machine.release("GET \(rig.path)/artifacts/a1")
        await reading
        #expect(opened == 0 && !FileManager.default.fileExists(atPath: root.path))
    }

    /// What the store asks first is the key prompt: y alone for what ends something.
    @Test func aQuestionOfTheBoardsIsAKeyPrompt() {
        let store = MachineBoardRig().store
        var said: [String?] = []
        let plain = BoardAsk(title: "Move it?", message: "It starts.", verb: "Move", wantsReason: false, destructive: false) { said.append($0) }
        #expect(TicketAsking.prompt(plain, store).accepts == .yOrReturn && TicketAsking.prompt(plain, store).facts.first?.value == "It starts.")
        #expect(TicketAsking.prompt(plain, store).send(.yes) == nil && said == [nil])
        let ends = BoardAsk(title: "Delete it?", message: "Why", verb: "Delete", wantsReason: true, destructive: true) { said.append($0) }
        #expect(TicketAsking.prompt(ends, store).accepts == .yOnly)
        #expect(TicketAsking.prompt(ends, store).send(.text("Twice")) == nil && said == [nil, "Twice"])
    }

    @Test func onlyWhatIsLookedAtIsOpenedAndItsNameIsPlain() throws {
        let artifact: TicketArtifact = try (["id": "a/../1", "kind": "screenshot", "label": "Home", "name": "../../x/shot:1.png"] as WireValue).decoded()
        #expect(TicketArtifacts.fileName(artifact) == "a-..-1-shot-1.png")
        #expect(TicketArtifacts.opens("shot.PNG") && TicketArtifacts.opens("run.har"))
        #expect(!TicketArtifacts.opens("run.command") && !TicketArtifacts.opens("page.html") && !TicketArtifacts.opens("x.app") && !TicketArtifacts.opens("none"))
    }

    @Test func aPatchIsReadAsLines() {
        let lines = TicketDiffView.lines("diff --git a b\nindex 1..2\n--- a\n+++ b\n@@ -1 +1 @@\n same\n-old\n+new")
        #expect(lines == [DiffLine(mark: .hunk, text: "@@ -1 +1 @@"), DiffLine(mark: .same, text: "same"), DiffLine(mark: .removed, text: "old"), DiffLine(mark: .added, text: "new")])
    }
}
