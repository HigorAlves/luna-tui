import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The `:` palette's commands: luna-tui's, minus quit, the foreman and the
/// plan chat. A name, its aliases, what its words mean, and what it says when
/// they are wrong.
struct PaletteCommandsTests {
    private func parse(_ line: String) -> Result<PaletteCommand, PaletteProblem> { PaletteCommands.parse(line) }
    private func why(_ line: String) -> String? { if case .failure(let p) = parse(line) { p.message } else { nil } }

    @Test func itHasTheTUIsCommandsAndNotTheOnesLeftOut() {
        #expect(Set(PaletteCommands.all.map(\.name)) == [
            "new", "filter", "repo", "open", "group", "fold", "unfold", "setup", "whole", "dismiss", "waive", "accept", "finding",
            "slots", "drain", "resume", "start", "floor", "running", "inbox", "digest", "prs", "backlog", "economy", "tickets", "compliance",
            "ticket-edit", "context", "dedup", "dup", "undup", "slack", "jira", "help", "spec", "audit", "report",
        ])
        for gone in ["q", "quit", "foreman", "chat", "plan"] {
            #expect(PaletteCommands.named(gone) == nil)
            #expect(why(gone) == "Unknown command: \(gone). Try :help.")
        }
    }

    @Test func namesAndAliasesAreUniqueAndEveryLabelFits() {
        let names = PaletteCommands.all.flatMap { [$0.name] + $0.aliases }
        #expect(Set(names).count == names.count)
        #expect(PaletteCommands.all.allSatisfy { $0.label.count <= 40 && !$0.label.isEmpty })
        #expect(PaletteCommands.named("pulls")?.name == "prs")
        #expect(PaletteCommands.named("?")?.name == "help")
    }

    @Test(arguments: [
        ("new", .new(nil)), (" new  Fix the rung ", .new("Fix the rung")), ("filter", .filter("")), ("filter luna #3", .filter("luna #3")),
        ("repo", .repo(nil)), ("repo luna-tui", .repo("luna-tui")), ("start", .start), ("open #a1b2", .open("a1b2")), ("open LUNA-14", .open("LUNA-14")),
        ("group age", .group(.age)), ("fold", .fold), ("unfold", .unfold), ("setup luna-tui", .setup("luna-tui")), ("whole", .whole),
        ("dismiss f3", .dismiss("f3", reason: nil)), ("dismiss f3 not a bug", .dismiss("f3", reason: "not a bug")),
        ("waive D1 same token", .waive("D1", reason: "same token")), ("accept D1 as it is", .accept("D1", reason: "as it is")),
        ("finding nit rename x", .finding(.nit, title: "rename x")), ("slots 3", .slots(3)), ("drain", .drain), ("resume", .resume),
        ("floor", .view(.floor)), ("prs", .view(.pulls)), ("pulls", .view(.pulls)), ("slack", .view(.slack)), ("tickets", .view(.tickets)),
        ("ticket-edit Thanks, done.", .ticketEdit("Thanks, done.")), ("context repo luna", .context(.repo, "luna")),
        ("dedup duplicate 2", .dedup(.duplicate(2))), ("dedup related 1, 3,1", .dedup(.related([1, 3]))), ("dedup neither", .dedup(.neither)),
        ("dup a1b2", .duplicateOf("a1b2")), ("undup", .undoDuplicate), ("jira", .jira(nil)), ("jira plat-12", .jira("PLAT-12")),
        ("help", .help), ("?", .help), ("spec https://www.figma.com/design/x", .design(.spec("https://www.figma.com/design/x"))),
        ("audit staging", .design(.audit("staging"))), ("report", .report),
    ] as [(String, PaletteCommand)])
    func aLineIsItsCommand(_ line: String, _ command: PaletteCommand) {
        #expect(parse(line) == .success(command))
    }

    @Test(arguments: [
        ("", "Type a command."), ("open", "open takes a ticket, e.g. :open LUNA-14"), ("group colour", "group takes stage, repo or age"),
        ("setup", "setup takes a repository, e.g. :setup luna-tui"), ("dismiss", "dismiss takes a finding, e.g. :dismiss f3 not a bug"),
        ("waive D1", "waive takes a finding and a reason, e.g. :waive D1 same token"),
        ("accept D1 no", "accept takes a finding and a reason, e.g. :accept D1 as drawn"),
        ("finding huge x", "finding takes blocker, should_fix or nit, then a title, e.g. :finding nit rename x"),
        ("finding nit", "Say what the finding is, e.g. :finding nit rename x"), ("slots", "slots takes a number, e.g. :slots 3"),
        ("slots 0", "slots takes a number, e.g. :slots 3"), ("ticket-edit", "Say what to post, e.g. :ticket-edit <text>"),
        ("context", "context takes repo, project or text, then a value"), ("context repo", "context takes repo, project or text, then a value"),
        ("dedup", "dedup takes duplicate <n>, related <ns> or neither"), ("dedup duplicate 1,2", "Name one, e.g. :dedup duplicate 2"),
        ("dedup related", "Name them, e.g. :dedup related 1,3"), ("dedup related x", "x is not a number"), ("dup a1", "Give at least 4 characters of the ticket's id"),
        ("jira nope", "nope is not a Jira key like PLAT-123"), ("spec", "spec takes a Figma link, e.g. :spec https://www.figma.com/design/…"),
        ("audit", "audit takes a QA target, e.g. :audit staging"), ("nonsense x", "Unknown command: nonsense. Try :help."),
        ("drain now", "drain takes nothing after it"), ("floor 3", "floor takes nothing after it"),
    ])
    func aWrongLineSaysWhatItTakes(_ line: String, _ message: String) {
        #expect(why(line) == message)
    }

    @Test func longWordsAreCut() {
        #expect(parse("finding nit " + String(repeating: "x", count: 300)) == .success(.finding(.nit, title: String(repeating: "x", count: 200))))
        #expect(parse("dismiss f " + String(repeating: "y", count: 600)) == .success(.dismiss("f", reason: String(repeating: "y", count: 500))))
        #expect(why("waive f " + String(repeating: "y", count: 501)) != nil)
    }

    @Test func completionsNarrowByPrefixAndStopAtTheFirstSpace() {
        #expect(PaletteCommands.completions("").count == PaletteCommands.all.count)
        #expect(PaletteCommands.completions("fi").map(\.name) == ["filter", "finding"])
        #expect(PaletteCommands.completions("pu").map(\.name) == ["prs"], "an alias finds its command")
        #expect(PaletteCommands.completions("FI").map(\.name) == ["filter", "finding"])
        #expect(PaletteCommands.completions("filter ").isEmpty)
    }

    @Test func completionsFinishACommandsFirstWord() {
        #expect(PaletteCommands.wordCompletions("group ") == ["group stage", "group repo", "group age"])
        #expect(PaletteCommands.wordCompletions("group r") == ["group repo"])
        #expect(PaletteCommands.wordCompletions("finding s") == ["finding should_fix"])
        #expect(PaletteCommands.wordCompletions("finding nit x").isEmpty)
        #expect(PaletteCommands.wordCompletions("new a").isEmpty)
    }

    @Test func theOnesThatNameATicketSaySo() {
        #expect(Set(PaletteCommands.all.filter(\.onTicket).map(\.name)) == [
            "start", "whole", "dismiss", "waive", "accept", "finding", "dedup", "context", "dup", "undup", "repo", "jira", "ticket-edit",
        ])
    }

    @Test func aCommandThatCannotBeTakenBackSaysItAsks() {
        func risk(_ line: String) -> KeyRisk? { if case .success(let c) = parse(line) { c.risk } else { nil } }
        for line in ["dup a1b2"] { #expect(risk(line) == .destructive, "\(line)") }
        for line in ["drain", "slots 1", "setup x", "whole", "dismiss f", "waive D1 same token", "accept D1 as it is", "dedup neither", "undup",
                     "ticket-edit hi", "jira PLAT-1"] { #expect(risk(line) == .confirm, "\(line)") }
        for line in ["new", "filter x", "open LUNA-1", "group age", "fold", "resume", "floor", "help", "start", "repo x", "jira", "finding nit x",
                     "context repo x", "spec x", "audit x", "report"] { #expect(risk(line) == KeyRisk.none, "\(line)") }
    }

    @Test func aCommandThatAsksEndsInAnEllipsis() {
        let lines = ["jira": "jira PLAT-1", "dismiss": "dismiss f", "waive": "waive D same token", "accept": "accept D as drawn", "ticket-edit": "ticket-edit hi",
                     "dedup": "dedup neither", "dup": "dup a1b2", "setup": "setup x", "slots": "slots 2", "group": "group age", "open": "open LUNA-1",
                     "finding": "finding nit x", "context": "context repo x", "spec": "spec x", "audit": "audit x"]
        for entry in PaletteCommands.all {
            guard case .success(let command) = parse(lines[entry.name] ?? entry.name) else { Issue.record("\(entry.name)"); continue }
            #expect(entry.asks == (command.risk != .none), "\(entry.name)")
            #expect(entry.title.hasSuffix("…") == entry.asks)
        }
    }

    // MARK: The palette while it is typed

    @Test func tabWalksTheCompletionsAndReturnRunsTheOnePicked() {
        var state = PaletteState(text: "fi")
        #expect(state.line == "fi", "two are left and none is picked: the text as typed")
        state.move(1)
        #expect(state.line == "filter")
        state.move(1); state.move(1)
        #expect(state.line == "filter", "round the end")
        state.move(-1)
        #expect(state.line == "finding")
        state.text = "un"
        #expect(state.line == "un", "typing lets the pick go")
        state.move(-1)
        #expect(state.line == "undup", "back from none is the last")
        #expect(PaletteState(text: "hel").line == "help", "the only one left is the one")
        #expect(PaletteState(text: "group r").line == "group r", "an argument is never finished unpicked")
        #expect(PaletteState(text: "context r").line == "context r")
        var order = PaletteState(text: "group r")
        order.move(1)
        #expect(order.line == "group repo")
        #expect(PaletteState(text: " fold ").line == "fold")
    }
}
