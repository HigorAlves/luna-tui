import Foundation

/// What the machine learned of one repository's token spend (`GET /economy?repo=`): facts, the tools a pack
/// never uses, the loop guard's events, the cost and each pack's envelope.
public struct Economy: Decodable, Equatable, Sendable {
    public struct Envelope: Decodable, Equatable, Sendable {
        public let samples: Int
        /// Nil while the machine is still learning it.
        public let envelope: Double?
        enum CodingKeys: String, CodingKey { case samples, envelope }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            samples = c.lenient(.samples) ?? 0
            envelope = c.lenient(.envelope)
        }
    }

    public struct GuardEvent: Decodable, Equatable, Sendable {
        public let action, at, runId, pack: String
        public let calls: Int
        public let cause, failure: String?
        enum CodingKeys: String, CodingKey { case action, calls, cause, failure, at, runId, pack }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            action = OpsText.words(c.lenient(.action) ?? "")
            calls = c.lenient(.calls) ?? 0
            cause = c.lenient(String.self, .cause).map { OpsText.line($0) }
            failure = c.lenient(String.self, .failure).map { OpsText.line($0) }
            at = c.lenient(.at) ?? ""
            runId = OpsText.line(c.lenient(.runId) ?? "", max: 80)
            pack = OpsText.line(c.lenient(.pack) ?? "", max: 60)
        }
    }

    /// Effective tokens: what the stages ran on, and the machine's own overhead.
    public struct Cost: Decodable, Equatable, Sendable {
        public let exec, overhead, overheadShare: Double
        public let overheadUnpriced: Int
        enum CodingKeys: String, CodingKey { case exec, overhead, overheadShare, overheadUnpriced }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            exec = c.lenient(.exec) ?? 0
            overhead = c.lenient(.overhead) ?? 0
            overheadShare = c.lenient(.overheadShare) ?? 0
            overheadUnpriced = c.lenient(.overheadUnpriced) ?? 0
        }
        init() { (exec, overhead, overheadShare, overheadUnpriced) = (0, 0, 0, 0) }

        public var overheadLine: String {
            OpsNumbers.percent(overheadShare) + " overhead" + (overheadUnpriced > 0 ? " · \(OpsText.count(overheadUnpriced, "run")) had no token count" : "")
        }
    }

    public struct Fact: Decodable, Equatable, Sendable {
        public let id, family, source, state, text: String
        public let confirmations, contradictions, exercised, fired: Int
        enum CodingKeys: String, CodingKey { case id, family, source, state, text, confirmations, contradictions, exercised, fired }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            family = OpsText.line(c.lenient(.family) ?? "", max: 60)
            source = OpsText.line(c.lenient(.source) ?? "", max: 40)
            state = OpsText.line(c.lenient(.state) ?? "", max: 40)
            text = OpsText.line(c.lenient(.text) ?? "")
            confirmations = c.lenient(.confirmations) ?? 0
            contradictions = c.lenient(.contradictions) ?? 0
            exercised = c.lenient(.exercised) ?? 0
            fired = c.lenient(.fired) ?? 0
        }
    }

    public struct Tools: Decodable, Equatable, Sendable {
        public struct Proposal: Decodable, Equatable, Sendable {
            public let unit: String
            public let unusedRuns, cards: Int
            enum CodingKeys: String, CodingKey { case unit, unusedRuns, cards }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                unit = try c.decode(String.self, forKey: .unit)
                unusedRuns = c.lenient(.unusedRuns) ?? 0
                cards = c.lenient(.cards) ?? 0
            }
        }
        public let mask: [String]
        public let proposal: [Proposal]
        enum CodingKeys: String, CodingKey { case mask, proposal }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            mask = c.list(.mask)
            proposal = c.list(.proposal)
        }
    }

    public let envelopes: [String: Envelope]
    public let guardEvents: [GuardEvent]
    public let cost: Cost
    public let facts: [Fact]
    public let tools: [String: Tools]

    enum CodingKeys: String, CodingKey { case envelopes, guardEvents = "guard", cost, facts, tools }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        envelopes = c.lenient(.envelopes) ?? [:]
        guardEvents = c.list(.guardEvents)
        cost = c.lenient(.cost) ?? Cost()
        facts = c.list(.facts)
        tools = c.lenient(.tools) ?? [:]
    }

    // MARK: Rows

    public struct Row: Equatable, Sendable, Identifiable {
        public enum Section: String, CaseIterable, Sendable { case facts = "Facts", tools = "Tools", guardEvents = "Loop guard" }
        public enum Kind: Equatable, Sendable {
            case fact(Fact)
            case masked(pack: String, unit: String)
            case proposed(pack: String, Tools.Proposal)
            case guardEvent(GuardEvent)
        }
        public let id: String
        public let section: Section
        public let kind: Kind

        public var title: String {
            switch kind {
            case .fact(let f): f.text
            case .masked(let pack, let unit): OpsText.line("\(pack): \(unit)")
            case .proposed(let pack, let p): OpsText.line("\(pack): \(p.unit)")
            case .guardEvent(let g): "\(g.pack) · after \(OpsText.count(g.calls, "call"))"
            }
        }

        /// Its tag: a fact's state, "masked", "proposed", what the guard did.
        public var tag: String {
            switch kind {
            case .fact(let f): f.state
            case .masked: "masked"
            case .proposed: "proposed"
            case .guardEvent(let g): g.action.lowercased()
            }
        }

        public var detail: String {
            switch kind {
            case .fact(let f): "\(f.source) · \(f.family)"
            case .masked: "Left out of its runs"
            case .proposed(_, let p): "Unused in \(OpsText.count(p.unusedRuns, "run")) over \(OpsText.count(p.cards, "card"))"
            case .guardEvent(let g): g.cause ?? g.failure ?? ""
            }
        }

        /// Why a key does nothing on it; nil when it does.
        public var dropOff: String? {
            if case .fact(let f) = kind, f.state == "candidate" || f.state == "active" { return nil }
            return "only a candidate or active fact"
        }
        public var approveOff: String? { if case .proposed = kind { nil } else { "only on a proposed tool" } }
        public var restoreOff: String? {
            switch kind {
            case .masked, .proposed: nil
            case .fact, .guardEvent: "only on a masked or proposed tool"
            }
        }

        /// The pack whose proposal it is part of, and the tool.
        public var tool: (pack: String, unit: String)? {
            switch kind {
            case .masked(let pack, let unit): (pack, unit)
            case .proposed(let pack, let p): (pack, p.unit)
            case .fact, .guardEvent: nil
            }
        }
    }

    private static let states = ["active", "candidate", "promoted", "retired", "dropped"]

    /// Facts (active first), each pack's tools, then the newest loop-guard events.
    public var rows: [Row] {
        let byState = facts.enumerated().sorted { a, b in
            let x = Self.states.firstIndex(of: a.element.state) ?? 5, y = Self.states.firstIndex(of: b.element.state) ?? 5
            return (x, a.offset) < (y, b.offset)
        }.map { Row(id: "fact:\($0.element.id)", section: .facts, kind: .fact($0.element)) }
        let byPack = tools.sorted { $0.key < $1.key }.flatMap { pack, tools in
            tools.mask.map { Row(id: "mask:\(pack):\($0)", section: .tools, kind: .masked(pack: pack, unit: $0)) }
                + tools.proposal.map { Row(id: "proposal:\(pack):\($0.unit)", section: .tools, kind: .proposed(pack: pack, $0)) }
        }
        let events = guardEvents.sorted { $0.at > $1.at }.prefix(Self.guardRows).enumerated()
            .map { Row(id: "guard:\($0.element.runId):\($0.element.at):\($0.offset)", section: .guardEvents, kind: .guardEvent($0.element)) }
        return byState + byPack + events
    }

    static let guardRows = 20

    /// The tools a tap on a pack's proposal leaves out of its runs.
    public func proposed(_ pack: String) -> [String] { tools[pack]?.proposal.map { OpsText.line($0.unit) } ?? [] }

    public struct EnvelopeRow: Equatable, Sendable, Identifiable {
        public let name: String
        public let value: String
        public var id: String { name }
    }

    public var envelopeRows: [EnvelopeRow] {
        envelopes.sorted { $0.key < $1.key }.map { name, e in
            EnvelopeRow(name: OpsText.line(name, max: 60),
                        value: e.envelope.map { "\(OpsNumbers.compact($0)) calls" } ?? "Learning · \(OpsText.count(e.samples, "sample"))")
        }
    }
}

extension MachineClient {
    /// Nil when the economy is off on the machine (its routes aren't there).
    public func economy(_ repo: OpsRepo) async throws -> Economy? {
        do { return try await send("GET", OpsPaths.economy, query: ["repo": repo.raw]) }
        catch MachineError.api(404, _, _, _) { return nil }
    }

    /// A learned fact is wrong: never told again, nor learned again. False for one it doesn't hold.
    public func dropFact(_ id: String, _ repo: OpsRepo) async throws -> Bool {
        struct Answer: Decodable { let dropped: Bool }
        let answer: Answer = try await send("POST", OpsPaths.dropFact(id), body: ["repo": repo.raw])
        return answer.dropped
    }
    /// The tools proposed for that pack become its mask. False when it has no proposal.
    public func approveMask(_ pack: String, _ repo: OpsRepo) async throws -> Bool {
        struct Answer: Decodable { let approved: Bool }
        let answer: Answer = try await send("POST", OpsPaths.approveMask, body: ["repo": repo.raw, "pack": pack])
        return answer.approved
    }
    public func restoreMask(_ pack: String, unit: String, _ repo: OpsRepo) async throws -> Bool {
        struct Answer: Decodable { let restored: Bool }
        let answer: Answer = try await send("POST", OpsPaths.restoreMask, body: ["repo": repo.raw, "pack": pack, "unit": unit])
        return answer.restored
    }
}
