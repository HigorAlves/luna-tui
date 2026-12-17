import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The board's words: the eight stages, a card's id, what gh says about a PR.
struct BoardModelsTests {
    @Test func thePrefixComesFromTheFolder() {
        #expect(BoardLogic.prefix(forFolder: "luna-notch") == "LUNA")
        #expect(BoardLogic.prefix(forFolder: "Ghostex") == "GHOST")
        #expect(BoardLogic.prefix(forFolder: "site") == "SITE")
        #expect(BoardLogic.prefix(forFolder: "my_app2") == "MY")
        #expect(BoardLogic.prefix(forFolder: "---") == "TASK")
        #expect(BoardProject(name: "luna-notch").prefix == "LUNA")
        #expect(BoardLogic.displayId(prefix: "LUNA", number: 14) == "LUNA-14")
    }

    @Test func priorityHasBarsAndWords() {
        #expect(BoardPriority.allCases.map(\.bars) == [0, 1, 2, 3, 4])
        #expect(BoardPriority.urgent.label == "Urgent" && BoardPriority.none.label == "No priority")
    }

    @Test func aKindHasWordsASymbolAndGuidanceForTheAgent() {
        #expect(BoardTaskKind.allCases == [.task, .bug, .feature, .chore, .research, .docs])
        #expect(BoardTaskKind.allCases.map(\.label) == ["Task", "Bug", "Feature", "Chore", "Research", "Docs"])
        #expect(BoardTaskKind.allCases.allSatisfy { !$0.symbol.isEmpty })
        #expect(BoardTaskKind.task.guidance == nil, "a plain task adds nothing to the brief")
        for kind in BoardTaskKind.allCases where kind != .task {
            #expect(kind.guidance?.isEmpty == false, "\(kind) tells the agent how to work")
        }
        #expect(BoardTaskKind.bug.guidance?.contains("cause") == true, "a bug is found before it is fixed")
        #expect(BoardTaskKind.research.guidance?.contains("not change") == true, "research changes no code")
    }

    @Test func aTaskSavedBeforeKindsLoadsAsATask() throws {
        var board = Board()
        board.tasks = [BoardTask(number: 1, title: "Old", columnId: BoardStage.intake.rawValue, order: 1)]
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var json = try #require(JSONSerialization.jsonObject(with: encoder.encode(board)) as? [String: Any])
        var tasks = try #require(json["tasks"] as? [[String: Any]])
        for key in ["kind", "day", "comments", "estimateMinutes", "source", "actualSeconds"] { tasks[0].removeValue(forKey: key) }
        json["tasks"] = tasks
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(Board.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.tasks[0].kind == .task)
        #expect(back.tasks[0].title == "Old" && back.tasks[0].day == nil && back.tasks[0].comments.isEmpty && back.tasks[0].source == .you)
    }

    @Test func aBoardSavedWithFewerFieldsStillOpens() throws {
        let json = #"{"columns":[{"id":"intake","name":"Inbox"}],"tasks":[{"id":"6BA7B810-9DAD-11D1-80B4-00C04FD430C8","title":"T"}]}"#  // a board of before: its columns are read and dropped
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let b = try decoder.decode(Board.self, from: Data(json.utf8))
        #expect(b.collapsed == [.done])
        #expect(b.tasks.first?.columnId == BoardStage.intake.rawValue && b.settings == BoardSettings() && b.projects.isEmpty)
    }

    @Test func aBoardRoundTripsThroughJSON() throws {
        var board = Board()
        board.projects = [BoardProject(name: "luna-notch")]
        var task = BoardTask(number: 1, title: "Resume sessions", columnId: BoardStage.intake.rawValue, order: 1)
        task.day = "2026-10-21"; task.startMinute = 840; task.estimateMinutes = 45
        task.comments = [BoardComment(author: .agent, name: "orc flow", body: "Where it stands", kind: .summary)]
        task.checklist = [BoardCheck(text: "row comes back")]
        task.runs = [BoardRun(id: UUID(), agentSessionId: "abc", kind: .codex, startedAt: Date(timeIntervalSince1970: 100))]
        task.pullRequest = BoardPullRequest(number: 10, url: URL(string: "https://github.com/x/y/pull/10")!, state: .open, checks: .passing, additions: 4, deletions: 1)
        board.tasks = [task]
        board.view.properties = ["id"]
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(Board.self, from: try encoder.encode(board))
        #expect(back.projects == board.projects && back.collapsed == board.collapsed && back.view == board.view)
        #expect(back.tasks.first?.startMinute == 840 && back.tasks.first?.comments.first?.name == "orc flow")
        #expect(back.tasks.first?.title == "Resume sessions" && back.tasks.first?.runs.first?.kind == .codex)
        #expect(back.tasks.first?.pullRequest == task.pullRequest && back.tasks.first?.checklist.first?.text == "row comes back")
    }

    /// `gh pr list --json number,url,state,isDraft,additions,deletions,statusCheckRollup`
    @Test func ghPullRequestsParse() {
        func parse(_ s: String) -> BoardPullRequest? { BoardPullRequest.parse(listJSON: Data(s.utf8)) }
        let open = parse(#"[{"number":10,"url":"https://github.com/h/luna/pull/10","state":"OPEN","isDraft":false,"additions":412,"deletions":36,"statusCheckRollup":[{"conclusion":"SUCCESS"},{"conclusion":"SUCCESS"}]}]"#)
        #expect(open == BoardPullRequest(number: 10, url: URL(string: "https://github.com/h/luna/pull/10")!, state: .open, checks: .passing, additions: 412, deletions: 36))
        #expect(parse(#"[{"number":9,"url":"https://g/p/9","state":"OPEN","isDraft":true,"statusCheckRollup":[]}]"#)?.state == .draft)
        #expect(parse(#"[{"number":9,"url":"https://g/p/9","state":"OPEN","isDraft":true,"statusCheckRollup":[]}]"#)?.checks == BoardPullRequest.Checks.none)
        #expect(parse(#"[{"number":8,"url":"https://g/p/8","state":"OPEN","statusCheckRollup":[{"conclusion":"SUCCESS"},{"conclusion":"FAILURE"}]}]"#)?.checks == .failing)
        #expect(parse(#"[{"number":8,"url":"https://g/p/8","state":"OPEN","statusCheckRollup":[{"conclusion":"SUCCESS"},{"state":"PENDING"}]}]"#)?.checks == .running)
        #expect(parse(#"[{"number":7,"url":"https://g/p/7","state":"MERGED","statusCheckRollup":[]}]"#)?.state == .merged)
        #expect(parse(#"[{"number":6,"url":"https://g/p/6","state":"CLOSED"}]"#)?.state == .closed)
        #expect(parse("[]") == nil && parse("not json") == nil)
    }

    @Test func aDisplayANewerLunaChoseReadsAsTheDefaults() throws {
        let json = #"{"layout":"timeline","groupBy":"assignee","order":"random","doneWindow":"month","showRuns":false}"#
        let v = try JSONDecoder().decode(BoardViewOptions.self, from: Data(json.utf8))
        let d = BoardViewOptions()
        #expect(v.layout == d.layout && v.groupBy == d.groupBy && v.order == d.order && v.doneWindow == d.doneWindow)
        #expect(v.showRuns == false, "what it does know is kept")
        let b = try JSONDecoder().decode(Board.self, from: Data(#"{"view":{"layout":"timeline"},"projects":[{"id":"\#(UUID().uuidString)","name":"kept"}]}"#.utf8))
        #expect(b.projects.map(\.name) == ["kept"], "one unknown value never loses the board's state")
    }

    @Test func aTaskWithValuesANewerLunaAddedStillOpens() throws {
        let run = #"{"id":"\#(UUID().uuidString)","kind":"gemini","startedAt":"2026-10-21T10:00:00Z","state":"paused"}"#
        let comment = #"{"author":"bot","body":"hi","kind":"reaction"}"#
        let pr = #"{"number":4,"url":"https://g/p/4","state":"queued","checks":"flaky","additions":2,"deletions":1}"#
        let json = #"{"id":"\#(UUID().uuidString)","title":"From the future","kind":"epic","priority":"critical","agent":"gemini","source":"linear","runs":[\#(run)],"comments":[\#(comment)],"pullRequest":\#(pr)}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let t = try d.decode(BoardTask.self, from: Data(json.utf8))
        #expect(t.title == "From the future" && t.kind == .task && t.priority == .none && t.agent == .claudeCode && t.source == .you)
        #expect(t.runs.count == 1 && t.runs[0].kind == .claudeCode && t.runs[0].state == nil)
        #expect(t.comments.count == 1 && t.comments[0].body == "hi" && t.comments[0].kind == .note && t.comments[0].author == .luna)
        #expect(t.pullRequest?.number == 4 && t.pullRequest?.state == .open && t.pullRequest?.checks == BoardPullRequest.Checks.none && t.pullRequest?.additions == 2)
    }

    /// The machine's eight stages, the third called Plan, under Planning, Make and Ship.
    @Test func theStagesAreTheMachinesEightInThreeGroups() {
        #expect(BoardStage.allCases.map(\.name) == ["Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done"])
        #expect(BoardStage.allCases.map(\.rawValue) == ["intake", "triage", "plan", "build", "verify", "evidence", "ship", "done"])
        #expect(BoardStage.Group.allCases.map(\.label) == ["Planning", "Make", "Ship"])
        #expect(BoardStage.Group.allCases.map { g in BoardStage.allCases.filter { $0.group == g }.map(\.name) }
                == [["Intake", "Triage", "Plan"], ["Build", "Verify", "Evidence"], ["Ship", "Done"]])
        #expect(!BoardStage.allCases.contains { $0.name == "Approved" || $0.purpose.contains("Approved") })
    }
}
