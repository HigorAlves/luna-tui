import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Coordinator tools on Luna's MCP (Labs: Session tools, GxCoordinator pin
/// 40): only a coordinator lists `thread_propose`, `thread_send`,
/// `thread_read` and `work_update`, only a thread `thread_report`. A
/// proposal starts nothing: Start N threads, your click, starts them, each
/// in its own worktree; then the coordinator may `thread_send` to its own
/// threads only. Six at most. No tool approves, answers, merges or closes.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct CoordinatorToolsTests {
    final class Fakes {
        var made: [FakeTransport] = []
        var added: [RunFolder.Worktree] = []
    }

    private func setUp() -> (CoordinatorDesk, AgentSessionStore, Fakes) {
        let fakes = Fakes()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in
            let f = FakeTransport()
            fakes.made.append(f)
            return f
        })
        let worktrees = ThreadWorktrees(enabled: { true }, branches: { _ in [] }, exists: { _ in false },
                                        add: { fakes.added.append($0) })
        return (CoordinatorDesk(store: store, worktrees: worktrees), store, fakes)
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private let plan = #"""
    {"threads":[
      {"name":"Mod side","prompt":"Release on PostToolUse","engine":"claude","worktree":"luna/held-mod"},
      {"name":"HookServer release","prompt":"cancelHeld by tool id","engine":"Claude Code","worktree":"luna/held-server"},
      {"name":"Tests for both","prompt":"Tests, after 1 and 2 report","engine":"codex","worktree":"luna/held-tests"}]}
    """#

    @Test func onlyACoordinatorListsTheThreadTools() {
        func names(_ role: LunaMCPHost.Role, _ on: Bool = true) -> Set<String> {
            Set(LunaMCPHost.tools(ticket: false, sessionTools: on, role: role).compactMap { $0["name"] as? String })
        }
        #expect(names(.coordinator).isSuperset(of: ["thread_propose", "thread_send", "thread_read", "work_update"]))
        #expect(!names(.coordinator).contains("thread_report"))
        #expect(names(.thread).contains("thread_report"))
        #expect(names(.thread).isDisjoint(with: ["thread_propose", "thread_send", "thread_read", "work_update"]))
        #expect(names(.none).isDisjoint(with: CoordinatorTools.names))
        #expect(names(.coordinator, false).isDisjoint(with: CoordinatorTools.names), "off means as if never built")
        #expect(LunaMCPHost.Role(environment: ["LUNA_ROLE": "coordinator"]) == .coordinator)
        #expect(LunaMCPHost.Role(environment: ["LUNA_ROLE": "thread"]) == .thread)
        #expect(LunaMCPHost.Role(environment: [:]) == .none)
        #expect(ClaudeProtocol.lunaTools.contains("mcp__luna__thread_propose"), "Luna's own tool: no permission card for it")
        #expect(ClaudeProtocol.lunaTools.contains("mcp__luna__thread_report"))
        // Nothing among them approves, answers, merges, closes or deletes.
        for name in CoordinatorTools.names {
            #expect(!["approve", "answer", "merge", "close", "delete", "allow"].contains { name.contains($0) })
        }
    }

    @Test func aProposalParses() throws {
        let specs = try CoordinatorTools.proposal(from: plan, kind: .claudeCode).get()
        #expect(specs.map(\.name) == ["Mod side", "HookServer release", "Tests for both"])
        #expect(specs.map(\.engine) == [.claudeCode, .claudeCode, .codex])
        #expect(specs.map(\.branch) == ["luna/held-mod", "luna/held-server", "luna/held-tests"])
        #expect(CoordinatorTools.branch("Feature X!!", name: "x") == "luna/feature-x")
        #expect(CoordinatorTools.branch(nil, name: "Tests for both") == "luna/tests-for-both")
        #expect(CoordinatorTools.branch("main", name: "a") == "luna/main", "always under luna/")
        let seven = ModBridge.json(["threads": (1...7).map { ["name": "T\($0)", "prompt": "p"] }])
        #expect((try? CoordinatorTools.proposal(from: seven, kind: .claudeCode).get()) == nil, "six at most")
        #expect((try? CoordinatorTools.proposal(from: #"{"threads":[{"name":"","prompt":"p"}]}"#, kind: .claudeCode).get()) == nil)
        #expect((try? CoordinatorTools.proposal(from: #"{"threads":[{"name":"a","prompt":"p","engine":"apple"}]}"#, kind: .claudeCode).get()) == nil,
                "a thread runs where Luna's MCP reaches it: Claude Code or Codex")
        let twice = #"{"threads":[{"name":"a","prompt":"p"},{"name":"A","prompt":"q"}]}"#
        #expect((try? CoordinatorTools.proposal(from: twice, kind: .claudeCode).get()) == nil, "names tell threads apart")
    }

    @Test func aThreadsWorktreeIsBesideTheRepository() {
        let repo = URL(fileURLWithPath: "/tmp/luna-notch")
        let spec = CoordinatorTools.ThreadSpec(name: "Mod side", prompt: "p", engine: .claudeCode, branch: "luna/held-mod")
        let w = CoordinatorTools.worktree(repo: repo, spec: spec, branches: [], exists: { _ in false })
        #expect(w.folder.path == "/tmp/luna-notch-worktrees/held-mod")
        #expect(w.branch == "luna/held-mod")
        let taken = CoordinatorTools.worktree(repo: repo, spec: spec, branches: ["luna/held-mod"], exists: { _ in false })
        #expect(taken.branch == "luna/held-mod-2" && taken.folder.lastPathComponent == "held-mod-2")
    }

    @Test func aProposalStartsNothingUntilYourClick() async throws {
        let (desk, store, fakes) = setUp()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/luna-notch"), leads: true)
        let reply = desk.propose(from: lead, json: plan)
        #expect(!reply.isError)
        #expect(reply.text.contains("Nothing starts until"))
        #expect(desk.proposal(for: lead)?.threads.count == 3)
        #expect(store.sessions.count == 1 && fakes.added.isEmpty, "a proposal starts nothing")
        let started = try await desk.start(lead)
        #expect(started.count == 3)
        #expect(fakes.added.map(\.branch) == ["luna/held-mod", "luna/held-server", "luna/held-tests"])
        let threads = ThreadReports.threads(of: lead, in: store.sessions)
        #expect(threads.map(\.title) == ["Mod side", "HookServer release", "Tests for both"])
        #expect(threads.map(\.cwd.path) == fakes.added.map(\.folder.path), "each in its own worktree")
        #expect(threads.last?.kind == .codex)
        #expect(fakes.made[1].sent.first?.hasPrefix("Release on PostToolUse") == true)
        #expect(fakes.made[1].environment["LUNA_ROLE"] == "thread")
        #expect(desk.proposal(for: lead) == nil)
        await eventually { fakes.made[0].sent.contains { $0.contains("Started 3 threads") } }
        #expect(fakes.made[0].sent.contains { $0.contains("Started 3 threads") })
    }

    @Test func aCoordinatorSendsOnlyToItsOwnThreads() async throws {
        let (desk, store, fakes) = setUp()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"), leads: true)
        let other = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/q"), leads: true)
        let mine = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/a"), title: "Mod side", coordinator: lead)
        let theirs = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/q-worktrees/b"), title: "Theirs", coordinator: other)
        _ = theirs
        let sent = await desk.send(from: lead, json: #"{"thread":"mod side","message":"Rebase on main first."}"#)
        #expect(!sent.isError)
        await eventually { fakes.made[2].sent.contains("Rebase on main first.") }
        #expect(fakes.made[2].sent.contains("Rebase on main first."))
        let refused = await desk.send(from: lead, json: #"{"thread":"Theirs","message":"Stop."}"#)
        #expect(refused.isError, "another coordinator's thread is not its own")
        #expect(fakes.made[3].sent.isEmpty)
        let notLead = await desk.send(from: mine, json: #"{"thread":"Mod side","message":"x"}"#)
        #expect(notLead.isError, "only a coordinator sends to threads")
        let read = desk.read(from: lead, json: #"{"thread":"Mod side"}"#)
        #expect(!read.isError && read.text.contains("Mod side"))
        #expect(desk.read(from: lead, json: #"{"thread":"Theirs"}"#).isError)
    }

    @Test func sixThreadsAtMost() async throws {
        let (desk, store, _) = setUp()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"), leads: true)
        for n in 1...5 {
            _ = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/\(n)"), title: "T\(n)", coordinator: lead)
        }
        let two = #"{"threads":[{"name":"A","prompt":"p"},{"name":"B","prompt":"q"}]}"#
        #expect(desk.propose(from: lead, json: two).isError)
        #expect(desk.proposal(for: lead) == nil)
        #expect(!desk.propose(from: lead, json: #"{"threads":[{"name":"A","prompt":"p"}]}"#).isError)
    }

    @Test func workUpdateKeepsTheCoordinatorsList() async throws {
        let (desk, store, _) = setUp()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"), leads: true)
        let first = desk.workUpdate(from: lead, json: #"{"items":[{"title":"Release on PostToolUse","status":"moving","thread":"Mod side"},{"title":"Tests for both","status":"blocked","note":"waits on W2"}]}"#)
        #expect(!first.isError)
        #expect(store.sessions.first { $0.id == lead }?.work.map(\.id) == ["W1", "W2"])
        _ = desk.workUpdate(from: lead, json: #"{"items":[{"id":"W1","status":"done","note":"PR #33 opened"}]}"#)
        let work = try #require(store.sessions.first { $0.id == lead }?.work)
        #expect(work.first?.status == .done && work.first?.title == "Release on PostToolUse" && work.first?.note == "PR #33 opened")
        #expect(work.count == 2)
        #expect(desk.workUpdate(from: lead, json: #"{"items":[{"title":"x","status":"approved"}]}"#).isError)
        let leadSession = try #require(store.sessions.first { $0.id == lead })
        let saved = try #require(SavedSession(leadSession).session)
        #expect(saved.work == work)
    }

    @Test func aThreadReportsToItsCoordinator() async throws {
        let (desk, store, fakes) = setUp()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"), leads: true)
        let thread = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/a"), title: "Mod side", coordinator: lead)
        let reply = desk.report(from: thread, json: #"{"report":"Done: tool_use_id forwarded."}"#)
        #expect(!reply.isError)
        await eventually { fakes.made[0].sent.count == 1 }
        #expect(fakes.made[0].sent.first?.hasPrefix("Thread report · Mod side") == true)
        #expect(desk.report(from: lead, json: #"{"report":"x"}"#).isError, "a coordinator is no thread")
    }
}
