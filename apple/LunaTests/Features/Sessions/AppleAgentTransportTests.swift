import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Apple's runner as a transport: a turn's lifecycle on a scripted model
/// that calls the tools as Apple's would (no model call, no process), its
/// writes held on the queue (a fake hold here; `HeldReplyTests` holds one on
/// `HookServer`'s own), Stop denying what waits, and the earlier turns carried
/// as text.
@Suite(.tags(.process))
struct AppleAgentTransportTests {
    /// A model that runs a script: each turn calls its steps' tools, then
    /// streams its reply in pieces. What it was asked is kept.
    final class Scripted: AppleRunModel, @unchecked Sendable {
        typealias Step = @Sendable (AppleFileTools) async -> Void
        private let lock = NSLock()
        private var turns: [(steps: [Step], reply: [String], error: Error?)]
        private(set) var requests: [AppleTurnRequest] = []
        /// Called before the reply: tests wait on a held write here.
        var context = 4_096

        init(_ turns: [(steps: [Step], reply: [String], error: Error?)]) { self.turns = turns }

        func contextTokens() async -> Int { context }

        func respond(_ request: AppleTurnRequest, tools: AppleFileTools) -> AsyncThrowingStream<String, Error> {
            let turn = lock.withLock { () -> (steps: [Step], reply: [String], error: Error?) in
                requests.append(request)
                return turns.isEmpty ? ([], ["ok"], nil) : turns.removeFirst()
            }
            return AsyncThrowingStream { c in
                let task = Task {
                    for step in turn.steps { await step(tools) }
                    var so = ""
                    for piece in turn.reply {
                        if Task.isCancelled { break }
                        so += piece
                        c.yield(so)
                    }
                    if let e = turn.error { c.finish(throwing: e) } else { c.finish() }
                }
                c.onTermination = { _ in task.cancel() }
            }
        }

        var asked: [AppleTurnRequest] { lock.withLock { requests } }
    }

    /// The queue as the transport sees it: what was held, answered by the test.
    final class Desk: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var held: [(ask: AppleAsk, session: String, reply: HookServer.StreamReply, token: UUID)] = []
        private(set) var released: [UUID] = []
        var hold: AppleAgentTransport.Hold {
            { [self] ask, session, _, reply in
                let token = UUID()
                lock.withLock { held.append((ask, session, reply, token)) }
                return token
            }
        }
        var release: ClaudeCodeTransport.Release { { [self] token in lock.withLock { released.append(token) } } }
        var holds: [(ask: AppleAsk, session: String, reply: HookServer.StreamReply, token: UUID)] { lock.withLock { held } }
        var releases: [UUID] { lock.withLock { released } }
        func answer(_ body: String) { holds.last?.reply.send(body) }
        func waitForHold(_ n: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
            for _ in 0..<400 where holds.count < n { try? await Task.sleep(for: .milliseconds(5)) }
            if holds.count < n { Issue.record("no hold after about 2 s", sourceLocation: sourceLocation) }
        }
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("apple-transport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "let a = 1\n".write(to: dir.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        return dir
    }

    /// Every event the transport says, read by one task as it comes.
    final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [AgentEvent] = []
        private var taken = 0
        init(_ stream: AsyncStream<AgentEvent>) {
            Task { [weak self] in for await e in stream { self?.add(e) } }
        }
        private func add(_ e: AgentEvent) { lock.withLock { events.append(e) } }
        var all: [AgentEvent] { lock.withLock { events } }

        /// The events since the last turn's end, up to this turn's end (or a
        /// failure, or the end), within a few seconds.
        func turn() async -> [AgentEvent] {
            for _ in 0..<600 {
                let found = lock.withLock { () -> [AgentEvent]? in
                    let fresh = Array(events[taken...])
                    guard let end = fresh.firstIndex(where: { if case .turnEnded = $0 { true } else if case .failed = $0 { true } else if case .exited = $0 { true } else { false } }) else { return nil }
                    taken += end + 1
                    return Array(fresh[...end])
                }
                if let found { return found }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return lock.withLock { Array(events[taken...]) }
        }
    }

    @Test func aTurnStartsStreamsAndEndsFree() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([], ["Hel", "lo, ", "done."], nil)])
        let t = AppleAgentTransport(cwd: dir, model: model, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Say hello")
        let events = await heard.turn()
        guard case .started(let id) = events.first else { Issue.record("no start: \(events)"); return }
        #expect(id.hasPrefix("apple-"))
        let pieces = events.compactMap { if case .textDelta(let p) = $0 { p } else { nil } }
        #expect(pieces == ["Hel", "lo, ", "done."])
        #expect(events.contains(.message("Hello, done.")))
        guard case .turnEnded(let summary) = events.last else { Issue.record("no end"); return }
        #expect(summary.costUSD == 0)
        #expect(summary.model == AppleAgentTransport.modelName)
        #expect(events.contains { if case .usage(_, 4_096) = $0 { true } else { false } })
        #expect(model.asked.first?.prompt == "Say hello")
        #expect(model.asked.first?.instructions.contains("cannot run commands") == true)
        t.stop()
    }

    @Test func aToolCallIsARowAndOpensANewBubble() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([{ _ = await $0.call(.read(path: "A.swift", startLine: nil, endLine: nil)) }], ["It sets a."], nil)])
        let t = AppleAgentTransport(cwd: dir, model: model, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("What is in A.swift?")
        let events = await heard.turn()
        let started = events.firstIndex { if case .toolStarted(let r) = $0 { r.label == "Read · A.swift" } else { false } }
        let finished = events.firstIndex { if case .toolFinished(_, let out, false, _) = $0 { out.contains("1: let a = 1") } else { false } }
        let text = events.firstIndex { if case .textDelta = $0 { true } else { false } }
        #expect(started != nil && finished != nil && text != nil)
        if let started, let finished, let text { #expect(started < finished && finished < text) }
        // A row between: the reply's text is a bubble of its own.
        let bubbles = events.filter { if case .messageStarted = $0 { true } else { false } }.count
        #expect(bubbles == 2)
        t.stop()
    }

    @Test func aWriteJoinsTheQueueAndADenialIsTheModelsAnswer() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let answers = Answers()
        let model = Scripted([([{ answers.add(await $0.call(.write(path: "B.swift", contents: "let b = 2\n"))) }], ["Could not."], nil)])
        let desk = Desk()
        let t = AppleAgentTransport(cwd: dir, model: model, hold: desk.hold, release: desk.release)
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Make B.swift")
        await desk.waitForHold()
        let held = try #require(desk.holds.first)
        #expect(held.ask.tool == .write)
        #expect(held.ask.payload(sessionId: held.session, cwd: dir.path)["agent"] as? String == "apple", "no notch session pill")
        #expect(held.session.hasPrefix("apple-"))
        desk.answer(#"{"behavior":"deny","message":"Denied from Luna"}"#)
        _ = await heard.turn()
        #expect(answers.all == [AppleFileTools.declined])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("B.swift").path))
        t.stop()
    }

    @Test func anAllowWrites() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([{ _ = await $0.call(.edit(path: "A.swift", find: "1", replace: "3")) }], ["Changed."], nil)])
        let desk = Desk()
        let t = AppleAgentTransport(cwd: dir, model: model, hold: desk.hold, release: desk.release)
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Make a three")
        await desk.waitForHold()
        desk.answer(#"{"behavior":"allow","updatedInput":{}}"#)
        _ = await heard.turn()
        #expect(try String(contentsOf: dir.appendingPathComponent("A.swift"), encoding: .utf8) == "let a = 3\n")
        t.stop()
    }

    @Test func editsAllowedNeverHolds() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([{ _ = await $0.call(.write(path: "C.swift", contents: "c")) }], ["Made."], nil)])
        let desk = Desk()
        let t = AppleAgentTransport(cwd: dir, mode: "acceptEdits", model: model, hold: desk.hold, release: desk.release)
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Make C.swift")
        _ = await heard.turn()
        #expect(desk.holds.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("C.swift").path))
        // The composer's mode reaches the next turn's writes.
        try await t.setMode("plan")
        #expect(t.currentMode == "plan")
        t.stop()
    }

    @Test func stopDeniesWhatWaitsAndTakesItOffTheQueue() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let answers = Answers()
        let model = Scripted([([{ answers.add(await $0.call(.write(path: "D.swift", contents: "d"))) }], ["x"], nil)])
        let desk = Desk()
        let t = AppleAgentTransport(cwd: dir, model: model, hold: desk.hold, release: desk.release)
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Make D.swift")
        await desk.waitForHold()
        try? await Task.sleep(for: .milliseconds(20))   // the hold's token is kept
        t.stop()
        let saw = await heard.turn()
        #expect(saw.last == .exited(0))
        for _ in 0..<100 where answers.all.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(answers.all == [AppleFileTools.declined])
        #expect(desk.releases == desk.holds.map(\.token))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("D.swift").path))
    }

    @Test func interruptEndsTheTurnAndDeniesTheWrite() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([{ _ = await $0.call(.write(path: "E.swift", contents: "e")) }], ["x"], nil)])
        let desk = Desk()
        let t = AppleAgentTransport(cwd: dir, model: model, hold: desk.hold, release: desk.release)
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Make E.swift")
        await desk.waitForHold()
        try? await Task.sleep(for: .milliseconds(20))
        await t.interrupt()
        let events = await heard.turn()
        #expect(events.contains { if case .turnEnded = $0 { true } else { false } })
        #expect(!events.contains { if case .failed = $0 { true } else { false } })
        #expect(!desk.releases.isEmpty)
        t.stop()
    }

    @Test func theNextTurnCarriesTheEarlierOnes() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([], ["First answer."], nil), ([], ["Second."], nil)])
        let t = AppleAgentTransport(cwd: dir, model: model, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("First question")
        _ = await heard.turn()
        try await t.send("Second question")
        _ = await heard.turn()
        let prompt = try #require(model.asked.last?.prompt)
        #expect(prompt.contains("User: First question"))
        #expect(prompt.contains("You: First answer."))
        #expect(prompt.hasSuffix("Now:\nSecond question"))
        t.stop()
    }

    @Test func aRestingSessionCarriesItsMessages() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([], ["Sure."], nil)])
        let t = AppleAgentTransport(cwd: dir, resume: "apple-kept", model: model, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        t.carry([AgentMessage(role: .user, text: "Earlier ask"), AgentMessage(role: .assistant, text: "Earlier reply"),
                 AgentMessage(role: .user, text: "Not yet taken", waiting: .queued)])
        try await t.start()
        try await t.send("Go on")
        _ = await heard.turn()
        #expect(heard.all.first == .started(sessionId: "apple-kept"), "resumed by its own id")
        let prompt = try #require(model.asked.first?.prompt)
        #expect(prompt.contains("User: Earlier ask") && prompt.contains("You: Earlier reply"))
        #expect(!prompt.contains("Not yet taken"))
        t.stop()
    }

    /// Seen on device: a refused edit, then "I added the function". Luna says
    /// under the reply that nothing changed.
    @Test func aClaimedChangeWithNoWriteIsSaid() async throws {
        #expect(AppleAgentTransport.factCheck(reply: "I added the farewell function.", wrote: 0) == AppleAgentTransport.noChangeNote)
        #expect(AppleAgentTransport.factCheck(reply: "I added the farewell function.", wrote: 1) == nil)
        #expect(AppleAgentTransport.factCheck(reply: "The typo is on line 4.", wrote: 0) == nil)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([{ _ = await $0.call(.edit(path: "A.swift", find: "nowhere", replace: "x")) }], ["I replaced it."], nil)])
        let t = AppleAgentTransport(cwd: dir, mode: "acceptEdits", model: model, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Change it")
        let events = await heard.turn()
        #expect(events.contains(.message("I replaced it.\n\n_\(AppleAgentTransport.noChangeNote)_")))
        t.stop()
    }

    @Test func theEarlierTurnsStayWithinTheContext() {
        let long = (0..<200).map { AppleAgentTransport.Line(role: $0.isMultiple(of: 2) ? .user : .assistant, text: "turn \($0) " + String(repeating: "x", count: 200)) }
        let prompt = AppleAgentTransport.prompt("Now this", history: long, contextTokens: 4_096)
        #expect(prompt.count <= 4_096 * 3 / 4 + 200)
        #expect(prompt.contains("turn 199"), "the newest is kept")
        #expect(!prompt.contains("turn 0 "), "the oldest goes first")
        let huge = AppleAgentTransport.prompt(String(repeating: "y", count: 20_000), history: [], contextTokens: 4_096)
        #expect(huge.contains("left out"))
        #expect(huge.count < 4_096 * 3 * 3 / 10 + 200)
    }

    @Test func aFailureIsSaidAndAMissingFolderNeverStarts() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Scripted([([], ["Half"], AppleRunError.outgrewContext)])
        let t = AppleAgentTransport(cwd: dir, model: model, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Read everything")
        let events = await heard.turn()
        #expect(events.last == .failed(AppleRunError.outgrewContext.localizedDescription))
        t.stop()
        let gone = AppleAgentTransport(cwd: dir.appendingPathComponent("missing"), model: model, hold: Desk().hold, release: { _ in })
        await #expect(throws: AppleAgentTransport.NoFolder.self) { try await gone.start() }
    }

    @Test func theRealModelIsNeverCalledInTheTestHost() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = AppleAgentTransport(cwd: dir, hold: Desk().hold, release: { _ in })
        let heard = Heard(t.events)
        try await t.start()
        try await t.send("Hello")
        let events = await heard.turn()
        #expect(events.last == .failed(AppleRunError.noModelInTests.localizedDescription))
        t.stop()
    }

    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var all: [String] { lock.withLock { list } }
        func add(_ s: String) { lock.withLock { list.append(s) } }
    }
}

/// Apple's runner on `HookServer`'s own queue: the same card, the same click,
/// no session pill. In the serialized suite that holds the queue.
extension HeldReplyTests {
    @Test func anAppleWriteIsTheNotchsCardAndItsDenialReachesTheModel() async throws {
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.pendingApproval = nil
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("apple-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let answers = AppleAgentTransportTests.Answers()
        let model = AppleAgentTransportTests.Scripted([([{ answers.add(await $0.call(.write(path: "Q.swift", contents: "q"))) }], ["No."], nil)])
        let tasksBefore = IslandState.shared.tasks.count
        let t = AppleAgentTransport(cwd: dir, model: model)
        try await t.start()
        try await t.send("Write Q.swift")
        for _ in 0..<400 where IslandState.shared.pendingApproval == nil { try? await Task.sleep(for: .milliseconds(5)) }
        let card = try #require(IslandState.shared.pendingApproval)
        #expect(card.sessionId.hasPrefix("apple-"))
        #expect(card.tool == "Write")
        #expect(IslandState.shared.tasks.count == tasksBefore, "Apple's runner has no notch session pill")
        #expect(AgentApproval(held: card).kind == .fileChange)
        HookServer.shared.decide(.deny, for: card.id)
        for _ in 0..<400 where answers.all.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(answers.all == [AppleFileTools.declined])
        t.stop()
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.pendingApproval = nil
    }
}
