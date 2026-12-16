import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// GitHub as the Luna machine's alone: a connected machine's lists are read at once, and whether it reads is its own setting.
@MainActor
@Suite(.serialized)
struct GitHubReadsTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()

    private let prs = #"{"prs":[{"repo":"acme/web","number":28,"title":"PR","url":"https://github.com/acme/web/pull/28","author":"me","mine":true,"reviewRequested":false,"isDraft":false,"headRef":"f","baseRef":"main","fromFork":false,"reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"success","passed":1,"total":1,"failed":[],"all":[]},"unresolvedThreads":0,"split":"mine","localPath":null,"task":null,"updatedAt":"2026-11-27T10:00:00Z"}],"polledAt":"2026-11-27T10:01:00Z","error":null}"#

    private func connection() -> MachineConnection {
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.answer("GET /github/prs", 200, prs)
        machine.answer("GET /github/prs/all", 200, prs)
        machine.answer("GET /github/accounts", 200, #"{"accounts":[{"id":"c1","host":"github.com","login":"me","polledAt":null,"error":null}],"owners":{},"repos":{}}"#)
        return MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: fake.token), isTestHost: false, host: fake.host, running: { [$0.github] },
                                 pause: { _ in await Task.yield() })
    }

    private func live(_ c: MachineConnection) async {
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
    }

    private func stop(_ c: MachineConnection) {
        fake.on = false
        c.configurationChanged()
    }

    @Test func aConnectedMachinesListsAreReadWhetherOrNotItsOwnReadsAreOn() async {
        machine.settings(.github, rev: 4)
        let c = connection()
        await live(c)
        #expect(c.github.accounts != nil && c.github.served == false)
        await eventually("read") { fake.inboxes.last?.snapshot.myPullRequests.map(\.id) == ["acme/web#28"] }
        stop(c)
    }

    @Test func theMachinesReadsAreSwitchedOnTheRevItWasReadAt() async {
        machine.settings(.github, rev: 4)
        let c = connection()
        await live(c)
        #expect(await c.github.change(enabled: true) == nil)
        #expect(machine.last("PATCH /settings/github")?.headers["If-Match"] == "4")
        #expect(c.github.served == true && !c.github.isSwitching)
        stop(c)
    }

    @Test func aChangeThatMovedMeanwhileIsReadAgainAndSaid() async {
        machine.settings(.github, rev: 4)
        let c = connection()
        await live(c)
        machine.answer("PATCH /settings/github", 409, #"{"error":"stale_rev","message":"The settings moved."}"#)
        let said = await c.github.change(enabled: true)
        #expect(said == "The Harness's GitHub settings changed meanwhile. Look at them and try again.")
        #expect(machine.count("GET /settings/github") >= 2)
        stop(c)
    }

    @Test func aMachineOlderThanItsSettingsHasNothingToSwitch() async {
        let c = connection()
        machine.answer("GET /settings/github", 404, #"{"error":"not_found","message":"no"}"#)
        await live(c)
        #expect(c.github.served == nil)
        #expect(await c.github.change(enabled: true) == "The Harness's GitHub settings weren't read yet.")
        #expect(machine.count("PATCH /settings/github") == 0)
        stop(c)
    }

    @Test func gitSaysWhyNothingNewIsRead() {
        #expect(GitDesk.notice(served: false) == GitAccountProblems.offLine)
        #expect(GitDesk.notice(served: true) == nil && GitDesk.notice(served: nil) == nil)
        #expect(GitOffline.machineDown("It isn't running.").reason == "It isn't running." && GitOffline.machineDown("x").command == "pnpm start")
        #expect(GitOffline.kind(error: nil, read: false) == .unread && GitOffline.kind(error: "", read: true) == nil)
        #expect(GitOffline.kind(error: "GitHub refused the token (401)", read: true)?.reason == "GitHub refused the token (401).")
        #expect(GitOffline.failed("x").opensSettings && !GitOffline.machineDown("x").opensSettings)
    }
}
