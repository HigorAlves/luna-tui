import Foundation

/// The factory's scoreboard (`scoreboard` in `GET /metrics`): time to an open PR by size, each stage's pass rate,
/// the causes of what did not pass, and the helper calls. A piece the machine doesn't send reads as none or empty.
public struct OpsScoreboard: Decodable, Equatable, Sendable {
    /// Tasks of one size whose PR opened in the window, in minutes; a size this app doesn't know stays as sent.
    public struct SizeTime: Decodable, Equatable, Sendable, Identifiable {
        /// Nil: the tasks with no size.
        public let size: String?
        public let tasks: Int
        /// First run to PR.
        public let wallMinutes: OpsMetrics.Stats
        /// Run time, without waits: what the target is measured on.
        public let machineMinutes: OpsMetrics.Stats
        public let targetMinutes: Double?
        /// Tasks whose machine minutes met the target.
        public let metTarget: Int?
        /// Medians per task.
        public let helperCalls, helperCostUsd: Double?
        public var id: String { size ?? "" }

        enum CodingKeys: String, CodingKey { case size, tasks, wallMinutes, machineMinutes, targetMinutes, metTarget, helperCalls, helperCostUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            size = c.lenient(.size)
            tasks = c.lenient(.tasks) ?? 0
            wallMinutes = c.lenient(.wallMinutes) ?? OpsMetrics.Stats()
            machineMinutes = c.lenient(.machineMinutes) ?? OpsMetrics.Stats()
            targetMinutes = c.lenient(.targetMinutes)
            metTarget = c.lenient(.metTarget)
            helperCalls = c.lenient(.helperCalls)
            helperCostUsd = c.lenient(.helperCostUsd)
        }
    }

    public struct TimeToPr: Equatable, Sendable {
        /// Tasks with no PR yet.
        public let open: Int
        public let bySize: [SizeTime]
    }

    /// One stage's runs started in the window.
    public struct StageRate: Decodable, Equatable, Sendable, Identifiable {
        public let stage: String
        public let runs, passed, failed, aborted: Int
        /// 0...1; nil when nothing passed, failed or was aborted.
        public let passRate: Double?
        public let medianRunsPerTask: Double?
        public let passedMinutes, notPassedMinutes: Double
        public var id: String { stage }

        enum CodingKeys: String, CodingKey { case stage, runs, passed, failed, aborted, passRate, medianRunsPerTask, passedMinutes, notPassedMinutes }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            stage = OpsText.line(try c.decode(String.self, forKey: .stage), max: 60)
            runs = c.lenient(.runs) ?? 0
            passed = c.lenient(.passed) ?? 0
            failed = c.lenient(.failed) ?? 0
            aborted = c.lenient(.aborted) ?? 0
            passRate = c.lenient(.passRate)
            medianRunsPerTask = c.lenient(.medianRunsPerTask)
            passedMinutes = c.lenient(.passedMinutes) ?? 0
            notPassedMinutes = c.lenient(.notPassedMinutes) ?? 0
        }
    }

    public struct Cause: Decodable, Equatable, Sendable, Identifiable {
        /// `sweep`, `scope`, `uncommitted`, `check_command`, `git`, `max_turns`, `schema`, `model_call`, `aborted`, `escalated`, `other`; others stay as sent.
        public let cause: String
        public let count: Int
        public let minutes: Double
        public var id: String { cause }

        enum CodingKeys: String, CodingKey { case cause, count, minutes }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            cause = OpsText.line(try c.decode(String.self, forKey: .cause), max: 60)
            count = try c.decode(Int.self, forKey: .count)
            minutes = c.lenient(.minutes) ?? 0
        }
    }

    public struct StageFailures: Decodable, Equatable, Sendable, Identifiable {
        public let stage: String
        public let causes: [Cause]
        public var id: String { stage }

        enum CodingKeys: String, CodingKey { case stage, causes }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            stage = OpsText.line(try c.decode(String.self, forKey: .stage), max: 60)
            causes = c.list(.causes)
        }
    }

    /// The helper calls of one stage family; nil: calls that named none.
    public struct Helper: Decodable, Equatable, Sendable, Identifiable {
        public let client: String?
        public let calls, failed: Int
        public let minutes, costUsd: Double
        public var id: String { client ?? "" }

        enum CodingKeys: String, CodingKey { case client, calls, failed, minutes, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            client = c.lenient(String.self, .client).map { OpsText.line($0, max: 60) }
            calls = try c.decode(Int.self, forKey: .calls)
            failed = c.lenient(.failed) ?? 0
            minutes = c.lenient(.minutes) ?? 0
            costUsd = c.lenient(.costUsd) ?? 0
        }
    }

    public let timeToPr: TimeToPr
    public let passRate: [StageRate]
    public let failures: [StageFailures]
    public let helpers: [Helper]

    /// No run in the window and no task waiting for a PR.
    public var isEmpty: Bool { timeToPr.open == 0 && timeToPr.bySize.isEmpty && passRate.isEmpty && failures.isEmpty }

    private struct Time: Decodable {
        let open: Int
        let bySize: [SizeTime]
        enum CodingKeys: String, CodingKey { case open, bySize }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            open = c.lenient(.open) ?? 0
            bySize = c.list(.bySize)
        }
    }

    enum CodingKeys: String, CodingKey { case timeToPr, passRate, failures, helpers }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let time: Time? = c.lenient(.timeToPr)
        timeToPr = TimeToPr(open: time?.open ?? 0, bySize: time?.bySize ?? [])
        passRate = c.list(.passRate)
        failures = c.list(.failures)
        helpers = c.list(.helpers)
    }
}
