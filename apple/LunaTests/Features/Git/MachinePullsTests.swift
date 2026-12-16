import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What a session, its composer and a board ticket ask of GitHub, through the machine instead of `gh`.
@MainActor
@Suite(.serialized)
struct MachinePullsTests {
    private let machine = FakeMachine()
    private final class World {
        var on = true
        var writer: MachineWriter = .login("me")
        var ran: [[String]] = []
        var git: [String: String] = ["rev-parse": "feat/x\n", "status": "", "push": "", "symbolic-ref": "origin/trunk\n"]
        var fails: String?
        var origin: GitHubRepoRef? = GitHubRepoRef(host: "github.com", owner: "acme", name: "web")
    }
    private let world = World()
    private let folder = URL(fileURLWithPath: "/r/web")

    private var pulls: MachinePulls {
        let client = MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" })
        return MachinePulls(isOn: { [world] in world.on }, client: { client }, writer: { [world] _ in world.writer }, origin: { [world] _ in world.origin },
                            git: { [world] args, _ in
            world.ran.append(args)
            let verb = args.first { !$0.hasPrefix("-") && $0 != "/r/web" } ?? ""
            if world.fails == verb { throw ComposerGit.Failure(message: "git: \(verb) failed") }
            return world.git[verb] ?? ""
        }, listed: { _ in [] })
    }

    // MARK: Which folder it serves

    @Test func itServesAGithubDotComFolderWhileTheMachineReads() {
        #expect(pulls.repo(of: folder) == "acme/web")
        #expect(pulls.repo(link: URL(string: "https://github.com/acme/api/pull/4")!, folder: folder) == "acme/api")
        // Another host's is the CLI's, as before: the machine has no route to it.
        #expect(pulls.repo(link: URL(string: "https://github.acme.com/a/b/pull/4")!, folder: folder) == nil)
        // Never a route of another name.
        for odd in ["https://github.com/..%2Ftasks/x/pull/4", "https://github.com/a/b%3Fc/pull/4", "https://github.com/%2E%2E/tasks/pull/4"] {
            #expect(pulls.repo(link: URL(string: odd)!, folder: folder) == nil, "\(odd)")
        }
        world.origin = GitHubRepoRef(host: "github.acme.com", owner: "a", name: "b")
        #expect(pulls.repo(of: folder) == nil)
        world.origin = nil
        #expect(pulls.repo(of: folder) == nil)
        world.on = false
        #expect(pulls.repo(link: URL(string: "https://github.com/acme/api/pull/4")!, folder: folder) == nil)
    }

    // MARK: The PR tab

    private static let threads = #"[{"id":"T1","path":"src/a.ts","line":8,"resolved":false,"outdated":false,"comments":[{"author":"jrocha","body":" why? ","at":"x"}]},{"id":"T2","path":"b","line":1,"resolved":true,"outdated":false,"comments":[]}]"#

    @Test func theTabReadsTheLinkedPullRequest() async throws {
        machine.answer("GET /github/prs/acme/web/28", 200, GitPullDetailsTests.detail(threads: Self.threads))
        let pr = try #require(await pulls.session(link: URL(string: "https://github.com/acme/web/pull/28"), folder: folder))
        #expect(pr.number == 28 && pr.title == "feat: export" && pr.isOpen && !pr.isDraft && pr.head == "feat/x" && pr.base == "main")
        #expect(pr.review == .changesRequested && pr.hasConflicts)
        #expect(pr.checks.map(\.state) == [.passed, .failed] && pr.failing.map(\.name) == ["lint"])
        #expect(pr.threads == [.init(path: "src/a.ts", line: 8, author: "jrocha", body: "why?")])
        #expect(world.ran.isEmpty, "the link says it all")
    }

    @Test func withNoLinkItIsItsBranchs() async throws {
        machine.answer("GET /github/prs/lookup", 200, #"{"pr":{"url":"https://github.com/acme/web/pull/28","number":28,"isDraft":false}}"#)
        machine.answer("GET /github/prs/acme/web/28", 200, GitPullDetailsTests.detail(state: "merged"))
        let pr = try #require(await pulls.session(link: nil, folder: folder))
        #expect(machine.last("GET /github/prs/lookup")?.query == ["repo": "acme/web", "branch": "feat/x"])
        #expect(!pr.isOpen)
        machine.answer("GET /github/prs/lookup", 200, #"{"pr":null}"#)
        #expect(await pulls.session(link: nil, folder: folder) == nil)
        world.fails = "rev-parse"
        #expect(await pulls.session(link: nil, folder: folder) == nil)
    }

    @Test func readyGoesAsTheRepositorysAccountOrNotAtAll() async throws {
        machine.answer("POST /github/prs/acme/web/28/ready", 200, #"{"ready":true}"#)
        try await pulls.ready(repo: "acme/web", number: 28)
        #expect(machine.count("POST /github/prs/acme/web/28/ready") == 1)
        world.writer = .refused("no GitHub account is chosen for acme/web")
        await #expect(throws: GitActions.Failure.self) { try await pulls.ready(repo: "acme/web", number: 28) }
        #expect(machine.count("POST /github/prs/acme/web/28/ready") == 1)
    }

    // MARK: The composer

    @Test func pushAndOpenPushesWithGitThenOpensByName() async throws {
        machine.answer("POST /github/pr", 201, #"{"url":"https://github.com/acme/web/pull/9","number":9,"isDraft":false}"#)
        let url = try await pulls.open(repo: "acme/web", folder: folder, title: "t", body: "b", base: "main")
        #expect(url?.absoluteString == "https://github.com/acme/web/pull/9")
        #expect(world.ran.last == ["-C", "/r/web", "push", "--set-upstream", "origin", "feat/x:feat/x"])
        #expect(machine.last("POST /github/pr")?.json == .object(["repo": "github.com/acme/web", "branch": "feat/x", "title": "t", "body": "b", "base": "main"]))
    }

    @Test func nothingIsPushedWhenItCantBeOpened() async throws {
        world.writer = .refused("no GitHub account is chosen for acme/web")
        await #expect(throws: GitActions.Failure.self) { _ = try await pulls.open(repo: "acme/web", folder: folder, title: "t", body: "", base: "main") }
        world.writer = .login("me")
        world.git["status"] = " M a.ts\n"
        await #expect(throws: ComposerGit.Failure.self) { _ = try await pulls.open(repo: "acme/web", folder: folder, title: "t", body: "", base: "main") }
        world.git["status"] = ""
        await #expect(throws: ComposerGit.Failure.self) { _ = try await pulls.open(repo: "acme/web", folder: folder, title: "t", body: "", base: "feat/x") }
        #expect(!world.ran.contains { $0.contains("push") } && machine.requests.isEmpty)
        world.fails = "push"
        await #expect(throws: ComposerGit.Failure.self) { _ = try await pulls.open(repo: "acme/web", folder: folder, title: "t", body: "", base: "main") }
        #expect(machine.requests.isEmpty)
    }

    @Test func aRefusalAfterThePushSaysTheBranchIsThere() async {
        machine.answer("POST /github/pr", 409, #"{"error":"no_account","message":"no GitHub account is chosen for acme/web"}"#)
        do { _ = try await pulls.open(repo: "acme/web", folder: folder, title: "t", body: "", base: "main"); Issue.record("opened") }
        catch { #expect(error.localizedDescription == "feat/x is pushed, but its pull request wasn't opened: no GitHub account is chosen for acme/web") }
    }

    @Test func theRepositoryIsReadOffTheCheckout() async {
        let repo = await pulls.repository("acme/web", folder: folder)
        #expect(repo == .init(name: "acme/web", url: URL(string: "https://github.com/acme/web")!, defaultBranch: "trunk"))
        world.fails = "symbolic-ref"
        #expect(await pulls.repository("acme/web", folder: folder).defaultBranch == "main")
        #expect(machine.requests.isEmpty)
    }

    @Test func aNumberIsLinkedOnceItIsThere() async throws {
        machine.answer("GET /github/prs/acme/web/28", 200, GitPullDetailsTests.detail())
        #expect(try await pulls.link(28, repo: "acme/web").absoluteString == "https://github.com/acme/web/pull/28")
        await #expect(throws: GitActions.Failure.self) { _ = try await pulls.link(29, repo: "acme/web") }
    }

    // MARK: @

    @Test func mentionsAreTheOpenOnesItSearchesAndTheOnesTheMachineLists() async {
        machine.respond("GET /github/search") { call in
            let pr = call.query["kind"] == "pr"
            return (200, #"{"items":[{"number":\#(pr ? 4 : 7),"title":"\#(pr ? "a pull" : "an issue")","url":"u","state":"open","author":"x"},{"number":99,"title":"old","url":"u","state":"closed","author":null}]}"#)
        }
        let client = MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" })
        let p = MachinePulls(isOn: { true }, client: { client }, writer: { _ in .unsaid }, origin: { _ in nil }, git: { _, _ in "" },
                             listed: { $0 == "acme/web" ? [GitHubRef(number: 5, title: "listed", kind: .pull), GitHubRef(number: 4, title: "a pull", kind: .pull)] : [] })
        let refs = await p.refs("acme/web", query: "")
        #expect(refs.map(\.number) == [7, 4, 5] && refs.map(\.kind) == [.issue, .pull, .pull])
        #expect(machine.calls.map { $0.query["q"] } == ["state:open", "state:open"])
        _ = await p.refs("acme/web", query: "warm pool")
        #expect(machine.calls.last?.query["q"] == "warm pool state:open")
        machine.fail("GET /github/search", .cannotConnectToHost)
        #expect(await p.refs("acme/web", query: "").map(\.number) == [5, 4], "what is listed, when nothing answers")
    }

    // MARK: A ticket's branch

    private func known(_ state: BoardPullRequest.State) -> BoardPullRequest {
        BoardPullRequest(number: 28, url: URL(string: "https://github.com/acme/web/pull/28")!, state: state, checks: .none, additions: 0, deletions: 0)
    }

    @Test func aTicketsPullRequestIsFoundByItsBranchAndReadByItsNumber() async throws {
        machine.answer("GET /github/prs/lookup", 200, #"{"pr":{"url":"https://github.com/acme/web/pull/28","number":28,"isDraft":false}}"#)
        machine.answer("GET /github/prs/acme/web/28", 200, GitPullDetailsTests.detail(files: #"[{"path":"a","additions":4,"deletions":1},{"path":"b","additions":2,"deletions":0}]"#))
        let found = await pulls.ticket(branch: "feat/x", repo: "acme/web", known: nil)
        #expect(found == .found(BoardPullRequest(number: 28, url: URL(string: "https://github.com/acme/web/pull/28")!, state: .open, checks: .failing, additions: 6, deletions: 1)))
        // Known and open: read by its number alone.
        let lookups = machine.count("GET /github/prs/lookup")
        _ = await pulls.ticket(branch: "feat/x", repo: "acme/web", known: known(.open))
        #expect(machine.count("GET /github/prs/lookup") == lookups)
        // Ended, and the branch has none open: it is still that one.
        machine.answer("GET /github/prs/acme/web/28", 200, GitPullDetailsTests.detail(state: "merged"))
        machine.answer("GET /github/prs/lookup", 200, #"{"pr":null}"#)
        #expect(await pulls.ticket(branch: "feat/x", repo: "acme/web", known: known(.open))?.pullRequest?.state == .merged)
        // None at all.
        #expect(await pulls.ticket(branch: "feat/y", repo: "acme/web", known: nil) == .some(.none))
        // What couldn't be read changes nothing.
        machine.fail("GET /github/prs/lookup", .cannotConnectToHost)
        #expect(await pulls.ticket(branch: "feat/y", repo: "acme/web", known: nil) == nil)
    }
}
