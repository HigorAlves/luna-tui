import Foundation
import Testing
@testable import LunaMachine

private func read<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

/// A scripted machine for the Docker routes: answers by "METHOD path" in order (the last answer repeats), keeps every request.
private final class Docker: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [(Int, String)]] = [:]
    private(set) var log: [URLRequest] = []

    func on(_ key: String, _ status: Int = 200, _ body: String) { lock.withLock { answers[key, default: []].append((status, body)) } }
    func requests(_ key: String) -> [URLRequest] { lock.withLock { log.filter { "\($0.httpMethod ?? "") \($0.url!.path())" == key } } }
    func body(_ key: String) -> WireValue? { requests(key).last?.httpBody.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let key = "\(request.httpMethod ?? "") \(request.url!.path())"
        let (status, body) = lock.withLock { () -> (Int, String) in
            log.append(request)
            guard var list = answers[key], !list.isEmpty else { return (404, #"{"error":"not_found","message":"nothing at \#(key)"}"#) }
            let first = list.count > 1 ? list.removeFirst() : list[0]
            answers[key] = list
            return first
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
    }

    var client: MachineClient { MachineClient(transport: self, tokenPath: "/tmp/token", token: { "t" }) }
}

private let gb: Double = 1_000_000_000

private let usage = """
{"kinds":{"images":{"totalBytes":52000000000,"reclaimableBytes":30000000000,"machineBytes":48000000000},
"buildCache":{"totalBytes":69000000000,"reclaimableBytes":18000000000,"machineBytes":null},
"volumes":{"totalBytes":20000000000,"reclaimableBytes":18000000000,"machineBytes":1000000000},
"containers":{"totalBytes":400000,"reclaimableBytes":0,"machineBytes":400000}},
"totalBytes":141000400000,
"lastRun":{"jobId":"j0","state":"done","createdAt":"2026-12-15T03:00:00Z","finishedAt":"2026-12-15T03:02:00Z",
"result":{"dryRun":false,"trigger":"schedule","items":[{"kind":"image","name":"hardness-runner-app:old","bytes":5000000000}],"freedBytes":5000000000,"failed":[]},"error":null},
"running":false}
"""

private func job(_ id: String, _ state: String, dryRun: Bool, items: String = #"[{"kind":"image","name":"hardness-runner-app:old","bytes":4000000000},{"kind":"build_cache","name":"build cache","bytes":2000000000}]"#, freed: Int = 6_000_000_000, failed: String = "[]") -> String {
    let result = state == "done" ? #"{"dryRun":\#(dryRun),"trigger":"person","items":\#(items),"freedBytes":\#(freed),"failed":\#(failed)}"# : "null"
    return #"{"id":"\#(id)","kind":"docker_cleanup","state":"\#(state)","createdAt":"2026-12-15T19:00:00Z","startedAt":null,"finishedAt":null,"error":null,"result":\#(result)}"#
}

@Suite struct DockerWireTests {
    @Test func usageReadsEachKindTheTotalAndTheLastRun() throws {
        let u: DockerUsage = try read(usage)
        #expect(u.kinds.map(\.kind) == [.images, .buildCache, .volumes, .containers], "in the order the pane shows them")
        #expect(u.kind(.images)?.totalBytes == 52 * gb && u.kind(.images)?.reclaimableBytes == 30 * gb && u.kind(.images)?.machineBytes == 48 * gb)
        #expect(u.kind(.buildCache)?.machineBytes == nil, "Docker can't tell the build cache's owner")
        #expect(u.totalBytes == 141_000_400_000 && !u.running)
        let last = try #require(u.lastRun)
        #expect(last.jobId == "j0" && last.state == .done && last.finishedAt == "2026-12-15T03:02:00Z")
        #expect(last.result?.trigger == .schedule && last.result?.freedBytes == 5 * gb && last.result?.items.first?.kind == .image)
        let none: DockerUsage = try read(#"{"kinds":{},"totalBytes":0,"lastRun":null,"running":true}"#)
        #expect(none.kinds.isEmpty && none.lastRun == nil && none.running, "a kind the machine leaves out is not shown")
    }

    @Test func aJobsResultReadsAsACleanup() throws {
        let j: MachineJob = try read(job("j1", "done", dryRun: true))
        #expect(j.kind == .dockerCleanup && j.isOver)
        let r = try #require(DockerCleanupResult(j.result))
        #expect(r.dryRun && r.items.count == 2 && r.items[1].kind == .buildCache && r.freedBytes == 6 * gb && r.failed.isEmpty)
        #expect(DockerCleanupResult(nil) == nil && DockerCleanupResult(.string("x")) == nil)
        let odd: DockerCleanupResult = try read(#"{"dryRun":false,"trigger":"later","items":[{"kind":"thing","name":"n","bytes":1}],"freedBytes":1,"failed":[]}"#)
        #expect(odd.trigger == .unknown && odd.items.first?.kind == .unknown, "a word Luna doesn't know yet is kept as unknown")
    }

    @Test func theRoutesAreTheContracts() async throws {
        #expect(MachineClient.DockerPaths.usage.encoded == "/docker/usage" && MachineClient.DockerPaths.cleanup.encoded == "/docker/cleanup")
        #expect(MachineClient.SettingsPaths.area(.docker).encoded == "/settings/docker")
        let m = Docker()
        m.on("GET /docker/usage", 200, usage)
        #expect(try await m.client.dockerUsage().totalBytes == 141_000_400_000)
        m.on("POST /docker/cleanup", 202, job("j1", "queued", dryRun: true))
        let started = try await m.client.startDockerCleanup(dryRun: true, key: "k-1")
        #expect(started.id == "j1" && started.kind == .dockerCleanup)
        let posted = try #require(m.requests("POST /docker/cleanup").last)
        #expect(posted.value(forHTTPHeaderField: "Idempotency-Key") == "k-1" && m.body("POST /docker/cleanup") == ["dryRun": true])
    }

    @Test func theSettingsValuesHaveTheMachinesDefaults() {
        let empty = DockerValues(values: [:])
        #expect(empty.schedule == .daily && empty.diskLimitGb == 80 && empty.keepBuildCacheGb == 20 && !empty.includeOther)
        var v = DockerValues(values: ["schedule": "weekly", "diskLimitGb": 120, "keepBuildCacheGb": 10, "includeOther": true, "later": "kept"])
        #expect(v.schedule == .weekly && v.diskLimitGb == 120 && v.keepBuildCacheGb == 10 && v.includeOther)
        v.schedule = .off
        v.diskLimitGb = 60
        #expect(v.values["schedule"] == "off" && v.values["diskLimitGb"] == 60 && v.values["later"] == "kept", "a key Luna doesn't know stays")
        #expect(DockerValues.Schedule.allCases.filter { $0 != .unknown }.map(\.title) == ["Off", "Daily", "Weekly"])
    }

    @Test func aSizeReadsInTheSystemsUnits() {
        #expect(DockerUsage.size(0) == ByteCountFormatter.string(fromByteCount: 0, countStyle: .file))
        #expect(DockerUsage.size(52 * gb) == ByteCountFormatter.string(fromByteCount: 52_000_000_000, countStyle: .file))
    }
}

@Suite struct DockerDeskTests {
    private func desk(_ m: Docker) async -> DockerDesk {
        await DockerDesk(client: { m.client }, pause: { _ in })
    }

    @MainActor @Test func itReadsTheUsageAndAnOlderMachineSaysSo() async throws {
        let m = Docker()
        m.on("GET /docker/usage", 200, usage)
        let d = await desk(m)
        await d.load()
        #expect(d.usage?.totalBytes == 141_000_400_000 && d.problem == nil && !d.isOlderMachine)

        let older = Docker()
        let o = await desk(older)
        await o.load()
        #expect(o.isOlderMachine && o.usage == nil, "404 on /docker/usage: a Harness without the cleanup")
        #expect(o.problem == DockerDesk.olderMachine)
    }

    @MainActor @Test func aCleanupIsADryRunFirstThenTheRealOneOnlyOnConfirm() async throws {
        let m = Docker()
        m.on("GET /docker/usage", 200, usage)
        m.on("POST /docker/cleanup", 202, job("dry", "queued", dryRun: true))
        m.on("POST /docker/cleanup", 202, job("real", "queued", dryRun: false))
        m.on("GET /jobs/dry", 200, job("dry", "running", dryRun: true))
        m.on("GET /jobs/dry", 200, job("dry", "done", dryRun: true))
        m.on("GET /jobs/real", 200, job("real", "done", dryRun: false))
        let d = await desk(m)
        await d.preview()
        guard case .preview(let shown) = d.phase else { Issue.record("want a preview, got \(d.phase)"); return }
        #expect(shown.items.count == 2 && shown.freedBytes == 6 * gb)
        #expect(m.body("POST /docker/cleanup") == ["dryRun": true] && m.requests("POST /docker/cleanup").count == 1, "the preview removes nothing")

        await d.confirm()
        guard case .done(let done) = d.phase else { Issue.record("want done, got \(d.phase)"); return }
        #expect(!done.dryRun && done.freedBytes == 6 * gb)
        #expect(m.body("POST /docker/cleanup") == ["dryRun": false])
        let keys = m.requests("POST /docker/cleanup").compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        #expect(keys.count == 2 && Set(keys).count == 2, "each run its own key")
        #expect(m.requests("GET /docker/usage").count == 1, "the usage is read again after a real cleanup")
    }

    @MainActor @Test func confirmWithoutAPreviewSendsNothing() async {
        let m = Docker()
        let d = await desk(m)
        await d.confirm()
        #expect(m.requests("POST /docker/cleanup").isEmpty && d.phase == .idle)
    }

    @MainActor @Test func aFailedJobSaysWhyAndAnOlderMachineCannotStartOne() async {
        let m = Docker()
        m.on("POST /docker/cleanup", 202, job("dry", "queued", dryRun: true))
        m.on("GET /jobs/dry", 200, #"{"id":"dry","kind":"docker_cleanup","state":"failed","createdAt":"x","startedAt":null,"finishedAt":"y","error":"docker answered nothing","result":null}"#)
        let d = await desk(m)
        await d.preview()
        #expect(d.phase == .failed("docker answered nothing"))
        d.dismiss()
        #expect(d.phase == .idle)

        let objected = Docker()
        objected.on("POST /docker/cleanup", 202, job("dry", "queued", dryRun: true))
        objected.on("GET /jobs/dry", 200, #"{"id":"dry","kind":"docker_cleanup","state":"failed","createdAt":"x","startedAt":null,"finishedAt":"y","error":{"error":"docker_down","message":"Docker isn't running."},"result":null}"#)
        let od = await desk(objected)
        await od.preview()
        #expect(od.phase == .failed("Docker isn't running."), "the machine's error object, in its words")

        let older = Docker()
        let o = await desk(older)
        await o.preview()
        #expect(o.isOlderMachine && o.phase == .failed(DockerDesk.olderMachine))
    }

    @MainActor @Test func aPreviewWithNothingToRemoveSaysSo() async {
        let m = Docker()
        m.on("POST /docker/cleanup", 202, job("dry", "queued", dryRun: true))
        m.on("GET /jobs/dry", 200, job("dry", "done", dryRun: true, items: "[]", freed: 0))
        let d = await desk(m)
        await d.preview()
        guard case .preview(let shown) = d.phase else { Issue.record("want a preview"); return }
        #expect(shown.items.isEmpty && !d.canConfirm, "nothing to confirm")
    }

    @MainActor @Test func theSettingsAreTheDockerAreaSavedAsAMergePatchOnItsRev() async throws {
        let m = Docker()
        m.on("GET /settings/docker", 200, #"{"area":"docker","rev":3,"enabled":true,"decided":true,"values":{"schedule":"daily","diskLimitGb":80,"keepBuildCacheGb":20,"includeOther":false}}"#)
        m.on("PATCH /settings/docker", 200, #"{"area":"docker","rev":4,"enabled":true,"decided":true,"values":{"schedule":"weekly","diskLimitGb":80,"keepBuildCacheGb":20,"includeOther":false}}"#)
        let area = SettingsAreaDesk(.docker, client: { m.client })
        await area.load()
        area.edit { v in var d = DockerValues(values: v); d.schedule = .weekly; v = d.values }
        #expect(await area.save())
        #expect(m.requests("PATCH /settings/docker").last?.value(forHTTPHeaderField: "If-Match") == "3")
        #expect(m.body("PATCH /settings/docker") == ["values": ["schedule": "weekly"]], "only what changed")
        #expect(area.area?.rev == 4)
    }
}
