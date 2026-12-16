import Foundation
import LunaCore
import Testing
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// What the session tools can reach, read off the sources: no write of the machine's but from
/// `ProposalDesk.accept` or a click, and never the machine's token.
struct SessionToolsScanTests {
    private static let package = LunaSources.root.deletingLastPathComponent().appending(path: "Packages/LunaMachine/Sources/LunaMachine")

    /// Every method of `MachineClient` that sends anything but a GET.
    private func writes() throws -> Set<String> {
        var out: Set<String> = []
        for url in try FileManager.default.contentsOfDirectory(at: Self.package, includingPropertiesForKeys: nil) where url.pathExtension == "swift" {
            var inClient = false, name: String?
            for line in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n") {
                if line.hasPrefix("extension MachineClient") || line.hasPrefix("public struct MachineClient:") { inClient = true } else if line.hasPrefix("}") { inClient = false }
                if inClient, let range = line.range(of: "public func ") { name = String(line[range.upperBound...].prefix { $0.isLetter || $0.isNumber }) }
                let sends = ["\"POST\"", "\"PUT\"", "\"PATCH\"", "\"DELETE\"", "await act(", "await patch(", "patchItem("].contains { line.contains($0) }
                if inClient, sends, let name, !line.contains("private func") { out.insert(name) }
            }
        }
        return out
    }

    private func tools() throws -> [LunaSources.File] { try LunaSources.all().filter { $0.path.contains("/Sessions/Live/SessionTools/") } }

    private func called(_ file: LunaSources.File) -> Set<String> {
        var out: Set<String> = []
        // Of the machine's client, or a domain's own way to it.
        for line in file.code {
            // Two names are a read's and a write's: these are the reads, by their arguments.
            let line = line.replacingOccurrences(of: ".backlog()", with: "").replacingOccurrences(of: ".patch(repo:", with: "")
            for m in line.matches(of: /(?:\$0|[cC]lient(?:\(\))?|jira\(\)|domains\.[a-z]+|github\([^)]*\)|machine|source)\.([a-zA-Z]+)\(/) { out.insert(String(m.1)) }
        }
        return out
    }

    @Test func theWritesAreFound() throws {
        let writes = try writes()
        for known in ["create", "take", "handOff", "decide", "merge", "close", "archive", "abort", "deleteTicket", "slackReply", "jiraComment", "openPR", "comment", "reply", "move", "start"] {
            #expect(writes.contains(known), "\(known)")
        }
        for read in ["tasks", "detail", "diff", "slackThread", "jiraIssue", "jiraSearch", "backlogItems", "prs"] { #expect(!writes.contains(read), "\(read)") }
    }

    /// The reads and the dispatch hold no write; the port holds these and no other.
    @Test func onlyThePortWritesAndOnlyThese() throws {
        let writes = try writes(), files = try tools()
        #expect(files.count >= 5)
        for file in files {
            let found = called(file).intersection(writes)
            // A source's `act`, however its closure is written; a proposal's own `act` is a value.
            #expect(file.code.joined(separator: "\n").firstMatch(of: /\.act\s*(\(|\{\s*(try|await|\$0|[a-z]\w*\s+in\b|\[))/) == nil, "\(file.name)")
            switch file.name {
            case "ProposalPort.swift":
                #expect(found == ["create", "comment", "reply", "openPR"], "\(found)")
                #expect(!file.contains("force"), "a session never forces")
            case "SessionToolDesk.swift":
                // Its own ticket's, told as the session's: nothing else here writes.
                #expect(found == ["editSubtask"], "\(found)")
                #expect(Set(LunaSources.enclosing(".editSubtask(", in: file).map(\.function)) == ["check"] && Set(LunaSources.enclosing("source.send(", in: file).map(\.function)) == ["update"])
                #expect(file.code.filter { $0.contains("source.send(") || $0.contains(".editSubtask(") }.allSatisfy { $0.contains("session:") }, "always marked")
            default: #expect(found.isEmpty, "\(file.name): \(found)")
            }
            for word in ["/decision", ".decide(", ".merge(", ".abort(", ".archive(", ".deleteTicket(", ".release(", ".move(", ".answerQuestion(", ".close("] { #expect(!file.contains(word), "\(file.name) \(word)") }
        }
    }

    /// The code as one text: no string but the code inside it, a chain broken over lines made whole.
    static func flat(_ code: [String]) -> String {
        let bare = code.map { line in
            line.replacing(/"(?:\\.|[^"\\])*"/) { m in
                " " + String(m.output).matches(of: /\\\(([^"]*)\)/).map { String($0.1) }.joined(separator: " ") + " "
            }.replacing(/\/\/.*$/, with: "")
        }.joined(separator: "\n")
        return bare.replacing(/\s*\n\s*(\??\.)/) { String($0.1) }
    }

    /// Values and the tools' own: nothing is reached through them.
    static let pure: Set<String> = ["Self", "SessionToolText", "SessionToolList", "SessionSources", "SessionAsks", "OutgoingText", "OpsText", "SlackPlaceWords", "ToolRate", "ProposalReader", "ProposalContent",
                                    "ProposalBook", "Date", "UUID", "String", "WireValue", "MachineDate", "JiraTyped", "RunState", "FeatureFlag", "BoardLogic", "InboxQueue", "SessionDocs", "SessionPlan",
                                    "MachineBoardMap", "GitHubRepoRef"]

    /// What a file reaches: each singleton by its whole path; each thing handed in by its method, and where it stands
    /// alone; each type by what is taken off it, called or not; each verb of a source or a client, whatever it is called on.
    static func reached(_ code: [String]) -> Set<String> {
        var out: Set<String> = []
        let text = flat(code)
        for m in text.matches(of: /\b([A-Z]\w+)\.shared((?:\??\.\w+(?:\(\))?)*)/) { out.insert("\(m.1).shared\(m.2)") }
        for m in text.matches(of: /(?:^|(func )|[^\w.])([a-z]\w*)\(\)((?:\??\.\w+)*)/) where m.1 == nil { out.insert("\(m.2)()\(m.3)") }
        for m in text.matches(of: /(?:^|[^\w.])([A-Z]\w+)\.([a-z]\w*)/) where !["shared", "self"].contains(m.2) && !pure.contains(String(m.1)) { out.insert("\(m.1).\(m.2)") }
        for m in text.matches(of: /\.(act|ask|send|keep|remove|resend|dismiss|perform|decide|approve|place|start|stop|delete|close)\b/) { out.insert(".\(m.1)") }
        return out
    }

    /// Exactly these, file by file: another method, another singleton, one kept under another name, fails.
    @Test func eachFileReachesExactlyThis() throws {
        let allowed: [String: Set<String>] = [
            "OutsideTools.swift": ["HookServer.taskId", "LunaMCPHost.same", "ModBridge.json", "PeerProcess.folder", "forgetAll()", "prune()", "take()", "AgentSessionStore.shared.sessions.contains", "BoardNavigator.shared.show", "desk().call"],
            "ProposalDesk.swift": ["HookServer.isTestHost", "HookServer.taskId", "ProposalDesk.isWorking", "ProposalDesk.say", "ProposalDesk.send", "ProposalDesk.ticketName", "ProposalDesk.turn", "SessionToolDesk.isOn", "SessionToolDesk.off", "isOn()", "now()", "port()", "watchClosing()", ".act", ".dismiss", ".send", ".start", "AgentSessionStore.shared.send", "AgentSessionStore.shared.sessions.first", "AgentSessionStore.shared.turn", "AgentSessionStore.shared.watch", "IslandState.shared.tasks.first",
                                   "BoardStore.shared.refuse", "BoardStore.shared.tickets?.planner.projects.visible", "FeatureFlags.shared.onChange", "HookServer.shared.send", "OutsideTools.shared.agentSession", "PlanSay.shared.say",
                                   "Self.shared", "SessionToolDesk.shared.current", "now().timeIntervalSince", "port().tickets"],
            "ProposalPort.swift": ["MachineConnection.shared.isSetUp", ".ask", "BoardStore.shared.tickets", "JiraStore.shared.machine", "MachinePulls.shared.client()", "MachinePulls.shared.writer", "RunController.shared.bind",
                                   "RunController.shared.handOff", "RunController.shared.held", "RunController.shared.reportPull", "SlackInbox.shared.isSetUp",
                                   "SlackInbox.shared.item", "SlackInbox.shared.reply", "jira().comment", "jira().create"],
            "SessionSources.swift": ["MachineConnection.shared.isSetUp", ".ask", "BoardStore.shared.board", "BoardStore.shared.tickets", "InboxDeck.shared.entries()", "JiraStore.shared.canRead", "JiraStore.shared.machine",
                                     "MachineConnection.shared.domains.ops", "MachineConnection.shared.domains.slack.thread", "MachineConnection.shared.github", "MachinePulls.shared.client().detail",
                                     "MachinePulls.shared.client().patch", "SlackInbox.shared.isSetUp", "SlackInbox.shared.items.values.filter",
                                     "SlackInbox.shared.machineWorkspaces.compactMap", "jira().issue", "jira().search"],
            "SessionToolDesk.swift": ["ComposerGit.run", "HookServer.isTestHost", "MachineBacking.words", "MachineConnection.shared.isSetUp", "MainActor.run", "SessionToolDesk.checkout", "SessionToolDesk.writer", "StartWork.name", "isOn()", "now()", "sources()", ".act", ".ask", ".dismiss", ".keep", ".send", "AgentSessionStore.shared.sessions.first", "BoardStore.shared.tickets", "FeatureFlags.shared.isOn", "MachinePulls.shared.writer", "runs().bind", "runs().blockedBinding",
                                      "runs().held", "runs().report", "runs().reportPull", "sessions().named", "sessions().sessions.contains", "sessions().sessions.first", "sessions().setPlan",
                                      "sources().board", "sources().tickets", "store().edit", "store().projectId", "store().readOnly"],
            "SessionToolList.swift": ["ProposalDesk.ticketsAtMost"], "SessionToolText.swift": [".place"],
            "StartWork.swift": ["MachineBacking.words", "MentionSources.resolve", "ProposalDesk.say", "SessionToolDesk.holdsTickets", "AgentSessionStore.shared.onBinds", "BoardStore.shared.board", "BoardStore.shared.task"],
        ]
        for file in try tools() {
            let may = try #require(allowed[file.name], "a file this doesn't know: \(file.name)")
            #expect(Self.reached(file.code).subtracting(may).isEmpty, "\(file.name) reaches more")
            #expect(may.subtracting(Self.reached(file.code)).isEmpty, "\(file.name): what it doesn't reach isn't allowed")
        }
        #expect(Set(try tools().map(\.name)) == Set(allowed.keys))
    }

    /// The scan sees what it is for: a verb of the board, a decision, a run's end, however it is written.
    @Test(arguments: ["store().delete([id])", "store().move(id, to: x)", "runs().stop(id)", "sessions().close(id)", "HookServer.shared.decide(.allow, for: id)", "BoardStore.shared.approve(id)",
                      "let s = BoardStore.shared", "RunController.shared.start(id)", #"let x = "\(HookServer.shared.decide(.allow, for: id))""#, "Task { await MachineConnection.shared.client.merge(x) }", "helper().send()",
                      "let s = runs()", "with(store()) { $0.x() }", "(runs()).stop(id)", "x = store().delete", "store()\n    .move(id)", "Inbox.approve(item, store: x)", "let f = Inbox.approve",
                      "MachineClient.live.merge(x)", "t.act { try await $0.merge(x) }", "source.start(id)", "RunController.init(x)", "x.perform(.allow)", "sessions().first?.close(id)", "x.close(id)", "s.tickets()?.act { try await $0.x() }", "let d = HookServer.decide"])
    func theScanSeesIt(_ line: String) {
        let known = ["store().readOnly", "store().edit", "store().comment", "runs().held", "BoardStore.shared.tickets", "HookServer.shared.send", "MachineConnection.shared.github"]
        #expect(!Self.reached(line.components(separatedBy: "\n")).subtracting(known).isEmpty, "\(line)")
    }

    /// The verbs of a source go where they are told to: to the machine's own ticket routes, and git is only read.
    @Test func eachVerbIsWhereItIsFor() throws {
        let files = Dictionary(uniqueKeysWithValues: try tools().map { ($0.name, $0) })
        let desk = try #require(files["SessionToolDesk.swift"])
        #expect(Set(desk.code.filter { $0.contains(".ask(") }.map { $0.trimmingCharacters(in: .whitespaces) }).count == 1 && desk.contains("source.ask({ try await $0.editSubtask("))
        #expect(desk.code.filter { $0.contains("ComposerGit.run(") }.count == 1)
        #expect(Set(desk.code.joined().matches(of: /await git\(\[([^\]]*)\]\)/).map { String($0.1) }) == [#""remote", "get-url", "origin""#, #""symbolic-ref", "--short", "HEAD""#, #""rev-parse", "HEAD""#])
        let port = try #require(files["ProposalPort.swift"])
        #expect(port.code.filter { $0.contains(".ask(") }.allSatisfy { $0.contains("$0.create(batch)") })
        let sources = try #require(files["SessionSources.swift"])
        #expect(Set(sources.code.flatMap { $0.matches(of: /\$0\.(\w+)\(/).map { String($0.1) } }) == ["detail", "diff", "backlog"], "reads")
    }

    @Test func slackGoesByTheInboxsOwnWay() throws {
        let port = try #require(try tools().first { $0.name == "ProposalPort.swift" })
        #expect(!port.contains("domains.slack") && port.contains("SlackInbox.shared.reply"), "its key, and its rule for a reply that may be there")
    }

    /// The port is made for the desk alone, and the desk's send is under `accept`.
    @Test func thePortIsTheDesks() throws {
        let uses = try LunaSources.files(containing: "ProposalPort")
        #expect(Set(uses.map(\.name)) == ["ProposalPort.swift", "ProposalDesk.swift"])
        let desk = try #require(try tools().first { $0.name == "ProposalDesk.swift" })
        #expect(Set(LunaSources.enclosing("port()", in: desk).map(\.function)) == ["send", "make"])
        #expect(Set(LunaSources.enclosing("await send(card", in: desk).map(\.function)) == ["accept"])
        #expect(Set(LunaSources.enclosing("await make(", in: desk).map(\.function)) == ["send"])
        // And `accept` is a click's: the card's own views, nobody else.
        // Its signature is its own: another type's `accept(` takes no `shown`.
        let accepts = try LunaSources.all().filter { $0.name != "ProposalDesk.swift" && $0.code.contains { $0.contains(".accept(") && $0.contains("shown:") } }
        #expect(accepts.map(\.name) == ["ProposalCards.swift"])
    }

    /// What a running session is launched with is `ClaudeCodeTransportTests.theRuleIsEachLaunchsOwn`; its process and
    /// its token, `LunaMCPBindingTests`.
    /// The machine's token is read by its transport alone: nothing the tools do names it.
    @Test func noToolReachesTheMachinesToken() throws {
        for file in try tools() {
            for word in ["MachineTokens", "machine-api-token", "MACHINE_API_TOKEN", "Keychain", "tokenItem"] { #expect(!file.contains(word), "\(file.name) \(word)") }
        }
        #expect(!SessionToolList.tools.contains { "\($0)".lowercased().contains("token") })
        // Its folder is denied to a Claude Code session while the tools are on; off, nothing is added.
        let rules = SessionToolList.denied(["Bash(gh api *)"], kind: .claudeCode, on: true)
        #expect(rules.first == "Bash(gh api *)" && rules.contains("Read(~/.config/hardness/**)"))
        #expect(ClaudeStream.disallowed(rules).contains("Read(~/.config/hardness/**)"))
        #expect(SessionToolList.denied(["a"], kind: .claudeCode, on: false) == ["a"] && SessionToolList.denied([], kind: .codex, on: true).isEmpty)
        // A session's process starts without it.
        #expect(MachineTokens.withoutToken(["MACHINE_API_TOKEN": "x", "PATH": "/bin"]) == ["PATH": "/bin"])
    }
}
