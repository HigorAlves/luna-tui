import Foundation
import Testing
@testable import LunaMachine

/// Slack as the backend's `packages/contracts/src/slack.ts` writes it.
enum SlackBodies {
    static func item(_ id: String = "T1:C1:1731000000.000100", workspace: String = #""T1""#, split: String = "needs_reply", more: String = "") -> String {
        #"{"id":"\#(id)","workspace":\#(workspace),"kind":"mention","channel":{"id":"C1","name":"incidents","kind":"channel"},"author":{"id":"U2","name":"Mika Kato","isBot":false},"text":"it crashes on wake","threadTs":null,"context":[{"ts":"1730999999.000100","user":{"id":"U3","name":"Rafa","isBot":false},"text":"before"}],"permalink":"https://acme.slack.com/x","ts":"2026-12-01T10:00:00.000Z","matched":["me"],"count":2,"replies":3,"youReplied":false,"seenAt":null,"doneAt":null,"snoozedUntil":null,"reopenedAt":null,"dueAt":"2026-12-01T10:30:00.000Z","overdue":false,"triage":{"priority":"P1","category":"question","expectsReply":true,"summary":"Crash on wake","why":"a VIP","draft":null,"refs":[],"deadline":null,"by":"model","triagedAt":"2026-12-01T10:00:01.000Z","overridden":false},"split":"\#(split)","linked":{"pr":null,"taskId":null}\#(more)}"#
    }
    static func workspace(_ id: String = "T1", name: String = "Acme", error: String = "null", more: String = "") -> String {
        #"{"id":"\#(id)","name":"\#(name)","credential":"c1","me":{"id":"U1","name":"higor","isBot":false},"polledAt":"2026-12-01T10:05:00.000Z","error":\#(error),"backoffUntil":null,"socket":"connected","quiet":false,"sla":{"P0":600,"P1":1800,"P2":3600,"P3":3600},"scope":"all","optedIn":4\#(more)}"#
    }
    static func snapshot(items: [String] = [item()], workspaces: [String] = [workspace()], watches: [String] = []) -> String {
        #"{"items":[\#(items.joined(separator: ","))],"watches":[\#(watches.joined(separator: ","))],"me":null,"polledAt":"2026-12-01T10:05:00.000Z","error":null,"socket":"connected","sla":{"P0":600,"P1":1800,"P2":3600,"P3":3600},"quiet":false,"workspaces":[\#(workspaces.joined(separator: ","))]}"#
    }
}

@Suite struct SlackWireTests {
    private func read<T: Decodable>(_ body: String, as: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: Data(body.utf8)) }

    @Test func anItemReadsWhole() throws {
        let i: MachineSlackItem = try read(SlackBodies.item(more: #","draft":{"id":"d1","kind":"reply","text":"on it","hash":"h","expiresAt":"2026-12-02T00:00:00Z"},"conversation":{"classification":{"kind":"bug","confidence":0.4,"by":"model","at":"x","records":{},"verdict":"ask"}}"#))
        #expect(i.workspace == "T1" && i.channel.name == "incidents" && i.author.name == "Mika Kato" && i.split == .needsReply)
        #expect(i.triage?.priority == .p1 && i.triage?.expectsReply == true && i.context.first?.user.name == "Rafa")
        #expect(i.ts == Date(timeIntervalSince1970: 1_796_119_200) && i.dueAt == i.ts.addingTimeInterval(1800))
        #expect(i.draft?.hash == "h" && i.kindOfThread == "bug" && i.asksKind)
    }

    @Test func aSnapshotKeepsWhatItCanReadAndEachWorkspacesOwnError() throws {
        let s: MachineSlackSnapshot = try read(SlackBodies.snapshot(items: [SlackBodies.item(), #"{"id":"broken"}"#, SlackBodies.item("T2:C9:1.1", workspace: #""T2""#)],
                                                                    workspaces: [SlackBodies.workspace(), SlackBodies.workspace("T2", name: "Globex", error: #""ratelimited""#)]))
        #expect(s.items.map(\.id) == ["T1:C1:1731000000.000100", "T2:C9:1.1"] && s.unreadable == 1)
        #expect(s.workspaces.map(\.error) == [nil, "ratelimited"] && s.workspaces[0].polledAt != nil && s.workspaces[0].scope == .all)
        #expect(s.mixes, "two workspaces: their tags show")
        #expect(try !read(SlackBodies.snapshot(), as: MachineSlackSnapshot.self).mixes)
    }

    /// A credential that hasn't said which workspace it is for has no id: it is said, and isn't counted as one that mixes.
    @Test func aWorkspaceWithNoIdYetIsStillSaid() throws {
        let waiting = #"{"id":null,"name":null,"credential":"c2","me":null,"polledAt":null,"error":"invalid_auth","backoffUntil":null,"socket":"off","quiet":false,"sla":{},"scope":"opted_in","optedIn":0}"#
        let s: MachineSlackSnapshot = try read(SlackBodies.snapshot(workspaces: [SlackBodies.workspace(), waiting]))
        #expect(s.workspaces.count == 2 && s.workspaces[1].id == "credential:c2" && s.workspaces[1].team == nil && !s.mixes)
    }

    @Test func valuesFromALaterBackendDontTakeTheItemWithThem() throws {
        let i: MachineSlackItem = try read(SlackBodies.item(split: "someday").replacingOccurrences(of: #""kind":"mention""#, with: #""kind":"huddle""#))
        #expect(i.split == .unknown && i.kind == .unknown)
    }

    @Test func aThreadReadsWithItsFilesAndItsError() throws {
        let t: MachineSlackThread = try read(#"{"id":"a","workspace":"T1","channel":{"id":"C1","name":"x","kind":"dm"},"threadTs":null,"messages":[{"ts":"1.1","at":"2026-12-01T10:00:00.000Z","author":{"id":"U1","name":"me","isBot":false},"text":"hi","files":[{"id":"F1","name":"log.txt","kind":"text"}],"editedAt":null,"mine":true}],"truncated":true,"error":"Slack timed out"}"#)
        #expect(t.messages.first?.files == ["log.txt"] && t.messages.first?.mine == true && t.truncated && t.error == "Slack timed out")
    }

    @Test func datesWithAndWithoutFractions() {
        #expect(MachineDate.read("2026-12-01T10:00:00Z") == MachineDate.read("2026-12-01T10:00:00.000Z"))
        #expect(MachineDate.read("2026-12-01T10:00:00.500Z")?.timeIntervalSince1970 == 1_796_119_200.5)
        #expect(MachineDate.read("soon") == nil)
        #expect(MachineDate.read(MachineDate.text(Date(timeIntervalSince1970: 1_796_119_200))) == Date(timeIntervalSince1970: 1_796_119_200))
    }

    /// Fields a later backend added: read when they are there, no harm when they aren't.
    @Test func vipsActionsAndCandidatesWhenTheMachineSaysThem() throws {
        let plain: MachineSlackItem = try read(SlackBodies.item())
        #expect(plain.vip == nil && plain.actions.isEmpty && plain.candidates.isEmpty && plain.relation == nil)
        let full: MachineSlackItem = try read(SlackBodies.item(more: #","vip":true,"actions":[{"id":"task","allowed":false,"reason":"already a ticket","confirm":null},{"id":"teleport","allowed":true,"reason":null,"confirm":null}],"conversation":{"shortlist":[{"slot":1,"id":"t1","kind":"open","otherSource":null,"title":"Crash on wake"}],"relation":{"type":"ask","target":null}}"#))
        #expect(full.vip == true && full.actions.map(\.id) == [.task, .unknown] && full.actions[0].reason == "already a ticket")
        #expect(full.candidates.map(\.title) == ["Crash on wake"] && full.relation?.type == .ask)
    }

    @Test func aThreadsFormattingReadsAndAPieceItCantReadLeavesThePlainText() throws {
        func runs(_ json: String) throws -> MachineSlackThread.Message {
            let t: MachineSlackThread = try read(#"{"messages":[{"ts":"1.1","author":{"id":"U1","name":"me","isBot":false},"text":"see x","runs":\#(json)}]}"#)
            return t.messages[0]
        }
        let m = try runs(#"[{"text":"see ","style":["bold"]},{"text":"x","link":"https://acme.com","style":["glow"]},{"text":"@mika","user":"U2"},{"text":"y","link":"javascript:alert(1)"}]"#)
        #expect(m.runs.map(\.text) == ["see ", "x", "@mika", "y"] && m.runs[0].style == [.bold] && m.runs[1].link?.host() == "acme.com")
        #expect(m.runs[2].isMention && m.runs[3].link == nil, "only http, https and mailto are links")
        #expect(try runs(#"[{"text":"see "},{"style":[]}]"#).runs.isEmpty && m.text == "see x")
    }

    @Test func aTicketAndARelationSayWhatTheyAreOf() async throws {
        let wire = Wire(201, #"{"id":"b1"}"#)
        #expect(try await wire.client.slackTask("T1:C1:1.1", title: "Crash", repo: "acme/app", key: "k") == "b1")
        #expect(wire.lastBody == ["title": "Crash", "repo": "acme/app"])
        _ = try await wire.client.slackTask("T1:C1:1.1", title: "Crash", key: "k")
        #expect(wire.lastBody == ["title": "Crash"])
        let item = Wire(200, SlackBodies.item())
        _ = try await item.client.slackRelation("T1:C1:1.1", .inProgress, target: "t1")
        #expect(item.lastBody == ["relation": "related_to_in_progress", "target": "t1"])
        _ = try await item.client.slackRelation("T1:C1:1.1", .newCandidate)
        #expect(item.lastBody == ["relation": "new_candidate"])
    }

    // MARK: What goes out

    private func sent(_ wire: Wire) throws -> (String, String, WireValue?) {
        let last = try #require(wire.last)
        return (last.httpMethod ?? "", last.url!.path(), wire.lastBody)
    }

    @Test func eachWriteGoesToItsItemAndSaysItsWorkspace() async throws {
        let wire = Wire(200, SlackBodies.item())
        let id = "T1:C1:1731000000.000100", at = "/slack/items/T1:C1:1731000000.000100"
        _ = try await wire.client.slackDone(id, true)
        #expect(try sent(wire) == ("PATCH", at, ["done": true]))
        _ = try await wire.client.slackSnooze(id, until: Date(timeIntervalSince1970: 1_796_119_200))
        #expect(try sent(wire) == ("PATCH", at, ["snoozedUntil": "2026-12-01T10:00:00Z"]))
        _ = try await wire.client.slackSnooze(id, until: nil)
        #expect(try sent(wire) == ("PATCH", at, ["snoozedUntil": .null]), "null wakes it; a key left out would change nothing")
        _ = try await wire.client.slackPriority(id, .p0)
        #expect(try sent(wire) == ("PATCH", at, ["priority": "P0"]))
        _ = try await wire.client.slackKind(id, "bug")
        #expect(try sent(wire) == ("PATCH", at, ["kind": "bug"]))
        _ = try await wire.client.slackUndo(id)
        #expect(try sent(wire).1 == at + "/undo")
        _ = try await wire.client.slackReply(id, text: "on it", nudge: true, draft: nil, key: "k1")
        #expect(try sent(wire) == ("POST", at + "/reply", ["text": "on it", "nudge": true]))
        #expect(wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == "k1")
    }

    /// Only a draft sent exactly as it was seen is the draft's tap.
    @Test func aReplyNamesTheDraftItWasSentFrom() async throws {
        let wire = Wire(200, SlackBodies.item())
        _ = try await wire.client.slackReply("T1:C1:1.1", text: "on it", draft: (id: "d1", hash: "h"), key: "k")
        #expect(wire.lastBody == ["text": "on it", "nudge": false, "draftId": "d1", "draftHash": "h"])
    }

    @Test func watchesGoToTheWorkspaceTheyName() async throws {
        let body = #"{"id":"w1","workspace":"T1","kind":"usergroup","value":"S1","label":"@platform","channels":[],"enabled":true,"builtin":false,"priority":"P1","createdAt":"x"}"#
        let wire = Wire(201, body)
        let watch = try await wire.client.addSlackWatch(workspace: "T1", kind: .usergroup, value: "S1", label: "@platform", priority: .p1, key: "k")
        #expect(watch.label == "@platform" && watch.priority == .p1 && watch.kind == .usergroup)
        #expect(wire.lastBody == ["workspace": "T1", "kind": "usergroup", "value": "S1", "label": "@platform", "channels": [], "priority": "P1"])
        let patched = Wire(200, body)
        _ = try await patched.client.patchSlackWatch("w1", enabled: false)
        #expect(patched.last?.httpMethod == "PATCH" && patched.lastBody == ["enabled": false])
        _ = try await patched.client.patchSlackWatch("w1", floor: .some(nil))
        #expect(patched.lastBody == ["priority": .null], "no floor any more")
        let gone = Wire(204, "")
        try await gone.client.deleteSlackWatch("w1")
        #expect(gone.last?.httpMethod == "DELETE" && gone.last?.url?.path() == "/slack/watches/w1")
        let groups = Wire(200, #"[{"workspace":"T1","id":"S1","handle":"platform","name":"Platform"}]"#)
        #expect(try await groups.client.slackUsergroups(workspace: "T1").first?.handle == "platform")
        #expect(groups.last?.url?.query() == "workspace=T1")
    }

    // MARK: The settings

    @Test func theAreasValuesReadAndWriteAsTheBackendKeepsThem() throws {
        let v: MachineSlackValues = try read(#"{"vips":["mika"],"muted":[],"p0Keywords":["incident"],"quietHours":{"start":"20:00","end":"08:00"},"replyClocks":{"P0":600,"P1":1800,"P2":null},"notes":"","markRead":true,"scope":"opted_in","intervalSeconds":60,"workspaces":{},"channelsWorkspace":null,"digest":{"workspace":"T1","channel":null,"at":"08:30"},"statusReport":null,"incidents":null,"bot":null,"imported":null}"#)
        #expect(v.vips == ["mika"] && v.quietHours == .init(start: 1200, end: 480) && v.replyClocks == [.p0: 600, .p1: 1800])
        #expect(v.scope == .optedIn && v.markRead && v.digest == .init(workspace: "T1", at: 510))
        #expect(MachineSlackValues.patch(scope: .all) == ["scope": "all"])
        #expect(MachineSlackValues.patch(quietHours: .some(nil)) == ["quietHours": .null])
        #expect(MachineSlackValues.patch(vips: ["U1"], quietHours: .init(start: 1200, end: 480), replyClocks: [.p0: 600, .p3: nil])
                == ["vips": ["U1"], "quietHours": ["start": "20:00", "end": "08:00"], "replyClocks": ["P0": 600, "P3": .null]])
        #expect(MachineSlackValues.patch(digest: .some(.init(workspace: "T1", at: 510))) == ["digest": ["workspace": "T1", "at": "08:30"]])
    }

    /// Whether outsiders read a channel, and who is in a group: as Slack said, or not at all.
    @Test func aPlaceSaysWhoReadsItWhenSlackDid() throws {
        func place(_ json: WireValue) throws -> MachineSlackPlace { try json.decoded() }
        let told = try place(["id": "G1", "name": "g", "kind": "mpim", "external": true, "members": [["id": "U1", "name": "Mika"], ["id": "U2", "name": "Ana"]]])
        #expect(told.external == true && told.members == ["Mika (U1)", "Ana (U2)"])
        let silent = try place(["id": "C1", "name": "c", "kind": "channel"])
        #expect(silent.external == nil && silent.members == nil)
    }
}
