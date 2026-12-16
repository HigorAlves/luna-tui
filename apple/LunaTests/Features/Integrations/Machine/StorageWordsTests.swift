import Foundation
import Testing
import LunaMachine
@testable import Luna

private func read<T: Decodable>(_ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
private let gb: Double = 1_000_000_000

@Suite struct StorageWordsTests {
    @Test func aKindSaysWhatIsNotInUseAndTheHarnesssPart() throws {
        let u: DockerUsage = try read(#"{"kinds":{"images":{"totalBytes":52000000000,"reclaimableBytes":30000000000,"machineBytes":48000000000},"buildCache":{"totalBytes":5000000000,"reclaimableBytes":0,"machineBytes":null}},"totalBytes":57000000000,"lastRun":null,"running":false}"#)
        let images = try #require(u.kind(.images)), cache = try #require(u.kind(.buildCache))
        #expect(StorageWords.detail(images) == "\(DockerUsage.size(30 * gb)) not in use · \(DockerUsage.size(48 * gb)) is the Harness's")
        #expect(StorageWords.detail(cache) == "All in use", "no part named when Docker can't tell whose it is")
        #expect(StoragePane.reclaimable(u) == "\(DockerUsage.size(30 * gb)) is not in use")
    }

    @Test func theLastRunSaysWhenWhyAndHowMuch() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-15T05:00:00Z"))
        let done: DockerCleanupRun = try read(#"{"jobId":"j","state":"done","createdAt":"2026-12-15T03:00:00Z","finishedAt":"2026-12-15T03:00:00.500Z","result":{"dryRun":false,"trigger":"schedule","items":[],"freedBytes":5000000000,"failed":[{"kind":"image","name":"x","bytes":1}]},"error":null}"#)
        let when = RelativeDateTimeFormatter().localizedString(for: try #require(ISO8601DateFormatter().date(from: "2026-12-15T03:00:00Z")).addingTimeInterval(0.5), relativeTo: now)
        #expect(StorageWords.lastRun(done, now: now) == "Last cleanup \(when), on the schedule: freed \(DockerUsage.size(5 * gb)). Docker refused 1.")
        let failed: DockerCleanupRun = try read(#"{"jobId":"j","state":"failed","createdAt":"2026-12-15T03:00:00Z","finishedAt":null,"result":null,"error":{"error":"docker_down","message":"Docker isn't running."}}"#)
        #expect(StorageWords.lastRun(failed, now: now).hasSuffix(": Docker isn't running.") && StorageWords.lastRun(failed, now: now).hasPrefix("Last cleanup failed"))
    }

    @Test func aDoneCleanupNamesWhatDockerRefused() throws {
        let clean: DockerCleanupResult = try read(#"{"dryRun":false,"trigger":"person","items":[],"freedBytes":6000000000,"failed":[]}"#)
        #expect(StoragePane.doneLine(clean) == "Freed \(DockerUsage.size(6 * gb)).")
        let refused: DockerCleanupResult = try read(#"{"dryRun":false,"trigger":"person","items":[],"freedBytes":1,"failed":[{"kind":"image","name":"runner:old","bytes":1}]}"#)
        #expect(StoragePane.doneLine(refused).hasSuffix("Docker refused 1 item: runner:old."))
    }
}
