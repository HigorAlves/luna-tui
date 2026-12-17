import AppKit
import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A domain made of `MachineDomainStore`, as the five are.
@MainActor
private final class LabelsDomain: MachineDomainStore<PlannerLabel> {
    var log: [String] = []

    override func read(_ listed: MachineClient.TaskList?) async throws {
        log.append("read")
        let asked = book.mark
        guard let list = try await ask({ try await $0.labels() }) else { log.append("dropped"); return }
        book.adopt(list.items.map { ($0.id, $0, $0.seq ?? 0) }, askedAt: asked)
    }

    override func heard(_ message: StreamMessage) {
        super.heard(message)
        switch message {
        case .entityUpdated(let entity) where entity.kind == .label:
            if let label = try? entity.decoded(as: PlannerLabel.self) { book.heard(entity.id, label, version: entity.seq) }
        case .entityDeleted(.label, let id, let seq): book.gone(id, version: seq)
        case .changed(let change): log.append("changed \(change.name)")
        default: break
        }
    }

    override func forget() {
        super.forget()
        log.append("forget")
    }

    var names: [String] { book.visible.values.map(\.name).sorted() }
}

private final class Told: @unchecked Sendable { var yes = false }

private extension MachineClient {
    func labels() async throws -> MachineList<PlannerLabel> {
        // The package's own `send` is internal: a settings read stands for the list's route.
        let area = try await settings(.planner)
        return try WireValue.object(area.values).decoded(as: MachineList<PlannerLabel>.self)
    }
}

private func label(_ id: String, _ name: String, seq: Int) -> WireValue { .object(["id": .string(id), "name": .string(name), "seq": .int(seq)]) }
private func json(_ id: String, _ name: String, seq: Int) -> String { #"{"id":"\#(id)","name":"\#(name)","seq":\#(seq)}"# }

@MainActor
struct MachineDomainStoreTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()

    private func connection() -> MachineConnection {
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"i1"}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.settings(.planner, values: ["items": .array([label("l1", "bug", seq: 3)])])
        return MachineConnection(client: MachineClient(transport: machine, tokens: fake.tokens), isTestHost: false, host: fake.host, running: { _ in [] },
                                 workspace: NotificationCenter(), now: { [fake] in fake.now }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    private func domain(on connection: MachineConnection) -> LabelsDomain {
        let domain = LabelsDomain(link: connection.link, now: { [fake] in fake.now })
        connection.register(domain)
        return domain
    }

    private func stop(_ connection: MachineConnection) {
        fake.on = false
        connection.configurationChanged()
    }

    @Test func itReadsAndHearsWhileAMachineIsSetUpAndForgetsWhenItIsNot() async {
        let c = connection(), d = domain(on: c)
        c.configurationChanged()
        await eventually("read") { d.status == .live && d.names == ["bug"] }
        #expect(d.readAt == fake.now && !d.isLoading && d.problem == nil && d.staleAge == nil)
        machine.entity(.label, "l2", seq: 4, json("l2", "chore", seq: 4))
        machine.entityDeleted(.label, "l1", seq: 5)
        machine.changed(.jira, #""site":"acme.atlassian.net""#)
        await eventually("heard") { d.names == ["chore"] && d.log.last == "changed jira" }
        fake.on = false
        c.configurationChanged()
        #expect(d.status == .off && d.names.isEmpty && d.readAt == nil && d.staleAge == nil && c.status == .off)
    }

    @Test func whileItIsDownItSaysWhyAndHowOldItIs() async {
        let c = connection(), d = domain(on: c)
        c.configurationChanged()
        await eventually("read") { d.status == .live }
        machine.fail("GET /health", .cannotConnectToHost)
        machine.drop()
        await eventually("down") { d.problem?.contains("isn't running") == true }
        fake.now += 90
        #expect(d.staleAge == 90 && d.names == ["bug"], "what was read stays, and says how old it is")
        stop(c)
    }

    @Test func aReadThatLandsAfterItWasTurnedOffIsDropped() async {
        let c = connection(), d = domain(on: c)
        machine.hold("GET /settings/planner")
        c.configurationChanged()
        await eventually("reading") { d.isLoading && machine.count("GET /settings/planner") == 1 }
        stop(c)
        machine.release("GET /settings/planner")
        await eventually("ended") { !d.isLoading }
        #expect(d.names.isEmpty && d.readAt == nil && d.log.last == "forget")
    }

    /// Off is asked again at each change of the settings: what holds nothing says nothing.
    @Test func forgettingNothingTellsNoView() async {
        let c = connection(), d = domain(on: c)
        c.configurationChanged()
        await eventually("read") { d.status == .live }
        stop(c)
        let told = Told()
        withObservationTracking { _ = d.book.visible; _ = d.readAt; _ = d.isLoading; _ = d.status } onChange: { told.yes = true }
        c.configurationChanged()
        #expect(!told.yes)
    }

    // MARK: Edits

    private struct Wire: Decodable { let name: String; let seq: Int }
    private let rename = Mirror<PlannerLabel>.Edit(id: "e1", changes: ["name": "mine"]) { value in
        value = try! WireValue.object(["id": "l1", "name": "mine"]).decoded(as: PlannerLabel.self)
    }
    private func versioned(_ name: String, seq: Int) -> Mirror<PlannerLabel>.Versioned {
        .init(try! label("l1", name, seq: seq).decoded(as: PlannerLabel.self), version: seq)
    }

    @Test func anEditIsShownSentAndEnded() async throws {
        let c = connection(), d = domain(on: c)
        c.configurationChanged()
        await eventually("read") { d.status == .live }
        var shown: [String] = []
        try await d.send(rename, on: "l1") { _ in
            shown = d.names
            return self.versioned("as taken", seq: 9)
        }
        #expect(shown == ["mine"] && d.names == ["as taken"] && !d.book["l1"].isPending)
        stop(c)
    }

    @Test func aStaleSeqKeepsTheTextBesideTheMachinesValue() async {
        let c = connection(), d = domain(on: c)
        c.configurationChanged()
        await eventually("read") { d.status == .live }
        let stale = MachineError.api(status: 409, code: "stale_seq", message: "name changed", current: ["id": "l1", "name": "theirs", "seq": 8])
        await #expect(throws: stale) {
            try await d.send(rename, on: "l1", current: { item in
                (try? item.decoded(as: PlannerLabel.self)).map { .init($0, version: $0.seq ?? 0) }
            }) { _ in throw stale }
        }
        #expect(d.names == ["theirs"] && d.book["l1"].conflict(on: "name")?.changes["name"] == "mine")
        stop(c)
    }

    @Test func anAnswerAfterItWasTurnedOffBringsNothingBack() async throws {
        let c = connection(), d = domain(on: c)
        c.configurationChanged()
        await eventually("read") { d.status == .live }
        try await d.send(rename, on: "l1") { _ in
            stop(c)
            return self.versioned("late", seq: 9)
        }
        #expect(d.names.isEmpty && d.book.isEmpty)
    }
}

/// The registry: every area one domain, none sending a thing before a machine is set up.
@MainActor
struct MachineRegistryTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()

    private func connection() -> MachineConnection {
        MachineConnection(client: MachineClient(transport: machine, tokens: fake.tokens), isTestHost: false, host: fake.host, running: { _ in [] },
                                 workspace: NotificationCenter(), pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    @Test func everyAreaIsOneDomainAndGitHubIsFirst() {
        let domains = connection().domains
        // Settings' Machine group listens last, and keeps no connection of its own.
        #expect(domains.all.count == 7 && domains.all.first === domains.github && domains.all.last === domains.settings)
    }

    @Test func withNoMachineSetUpNothingRunsAndNothingIsSent() async throws {
        fake.on = false
        let c = connection()
        c.configurationChanged()
        try await Task.sleep(for: .milliseconds(60))
        #expect(!c.isSetUp && c.status == .off && machine.requests.isEmpty && machine.streams == 0)
    }

    /// Another instance of the machine is another database: the stream isn't resumed across them.
    @Test func anotherInstanceIsAskedFromItsOwnList() async {
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"A"}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.header("GET /tasks", "X-Luna-Seq", "40")
        let c = connection()
        let ops = MachineOpsDomain(link: c.link)
        c.register(ops)
        c.configurationChanged()
        await eventually("open") { ops.status == .live }
        #expect(machine.streamCalls.last?.query == ["since": "40"])
        machine.entityDeleted(.label, "l1", seq: 55)
        machine.drop()
        await eventually("resumed past the list") { machine.streams == 2 }
        #expect(machine.streamCalls.last?.query == ["since": "55"])
        machine.resets(to: 70)
        machine.drop()
        await eventually("reset") { machine.streams == 3 }
        machine.replay([])
        machine.drop()
        await eventually("from the reset") { machine.streams == 4 }
        #expect(machine.streamCalls.last?.query == ["since": "70"])
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"B"}"#)
        machine.header("GET /tasks", "X-Luna-Seq", "3")
        machine.drop()
        await eventually("another machine") { machine.streams == 5 }
        #expect(machine.streamCalls.last?.query == ["since": "3"])
        c.configurationChanged()
    }

    /// The scripted machine keeps a settings area as the real one does.
    @Test func aSettingsAreaIsPatchedOnItsRev() async throws {
        machine.settings(.jira, rev: 7, values: ["repos": .object([:])])
        machine.credentials(FakeMachine.credential("c1", kind: .jira))
        let client = MachineClient(transport: machine, tokens: fake.tokens)
        #expect(try await client.settings(.jira).rev == 7)
        #expect(try await client.patch(.jira, MachineSettingsPatch(enabled: true), rev: 7).enabled)
        await #expect { try await client.patch(.jira, MachineSettingsPatch(enabled: false), rev: 7) } throws: {
            ($0 as? MachineError)?.current(as: MachineSettingsArea.self)?.rev == 8
        }
        #expect(try await client.credentials().map(\.last4) == ["9f2a"])
    }
}
