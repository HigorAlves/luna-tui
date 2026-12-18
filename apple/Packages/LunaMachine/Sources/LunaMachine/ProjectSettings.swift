import Foundation

/// A project's settings as Luna edits them: luna.yaml's keys exactly (`LunaConfig`, snake_case), kept as
/// they came, so what this build doesn't know goes back as it was. The tabs read and write their fields by
/// path; the rest is the Advanced editor's. Pure.
public struct ProjectSettings: Equatable, Sendable {
    public private(set) var values: [String: WireValue]
    public init(values: [String: WireValue] = [:]) { self.values = values }

    // MARK: By path

    /// The value at `path`; nil when it, or anything above it, isn't there.
    public subscript(_ path: String...) -> WireValue? {
        get { self[path] }
        set { self[path] = newValue }
    }

    public subscript(_ path: [String]) -> WireValue? {
        get {
            guard let first = path.first else { return .object(values) }
            var at = values[first]
            for key in path.dropFirst() {
                guard case .object(let o)? = at else { return nil }
                at = o[key]
            }
            return at
        }
        set { values = Self.put(newValue, at: path[...], in: values) }
    }

    /// Nil takes the key away, and an object left empty by it with it.
    private static func put(_ value: WireValue?, at path: ArraySlice<String>, in object: [String: WireValue]) -> [String: WireValue] {
        guard let key = path.first else { return object }
        var out = object
        if path.count == 1 {
            out[key] = value
        } else {
            let inner: [String: WireValue] = if case .object(let o)? = object[key] { o } else { [:] }
            let next = put(value, at: path.dropFirst(), in: inner)
            out[key] = next.isEmpty ? nil : .object(next)
        }
        return out
    }

    public func string(_ path: String...) -> String? { self[path]?.string }
    public func number(_ path: String...) -> Double? { self[path]?.number }
    public func bool(_ path: String...) -> Bool? { self[path]?.bool }
    public func strings(_ path: String...) -> [String]? {
        guard case .array(let a)? = self[path] else { return nil }
        return a.compactMap(\.string)
    }

    /// Sets a text; an empty one takes the key away.
    public mutating func setString(_ text: String?, _ path: String...) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self[path] = trimmed.isEmpty ? nil : .string(trimmed)
    }
    public mutating func setNumber(_ n: Double?, _ path: String...) {
        self[path] = n.map { $0.rounded() == $0 && abs($0) < 1e15 ? .int(Int($0)) : .double($0) }
    }
    public mutating func setInt(_ n: Int?, _ path: String...) { self[path] = n.map(WireValue.int) }
    public mutating func setBool(_ b: Bool?, _ path: String...) { self[path] = b.map(WireValue.bool) }
    public mutating func setStrings(_ list: [String]?, _ path: String...) {
        let kept = (list ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self[path] = kept.isEmpty ? nil : .array(kept.map(WireValue.string))
    }

    // MARK: Lists the tabs edit

    public var checks: [ProjectCheck] {
        get { list("checks").map(ProjectCheck.init) }
        set { self["checks"] = newValue.isEmpty ? nil : .array(newValue.map(\.value)) }
    }

    public var qaTargets: [ProjectQaTarget] {
        get { list("qa_targets").map(ProjectQaTarget.init) }
        set { self["qa_targets"] = newValue.isEmpty ? nil : .array(newValue.map(\.value)) }
    }

    public var freeze: [ProjectFreeze] {
        get { list("freeze").map(ProjectFreeze.init) }
        set { self["freeze"] = newValue.isEmpty ? nil : .array(newValue.map(\.value)) }
    }

    /// A map of name → value as text (toolchains, an engine per pack, an effort per pack).
    public func texts(_ path: String...) -> [String: String] {
        guard case .object(let o)? = self[path] else { return [:] }
        return o.compactMapValues { v in v.string ?? v.number.map { $0.rounded() == $0 ? String(Int($0)) : String($0) } }
    }
    public mutating func setTexts(_ map: [String: String], _ path: String...) {
        let kept = map.filter { !$0.key.isEmpty && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        self[path] = kept.isEmpty ? nil : .object(kept.mapValues { WireValue.string($0.trimmingCharacters(in: .whitespaces)) })
    }

    /// A map of name → number (engine budgets).
    public func numbers(_ path: String...) -> [String: Double] {
        guard case .object(let o)? = self[path] else { return [:] }
        return o.compactMapValues(\.number)
    }
    public mutating func setNumbers(_ map: [String: Double], _ path: String...) {
        self[path] = map.isEmpty ? nil : .object(map.mapValues { $0.rounded() == $0 ? .int(Int($0)) : .double($0) })
    }

    public var services: [String: ProjectService] {
        get {
            guard case .object(let o)? = self["services"] else { return [:] }
            return o.mapValues(ProjectService.init)
        }
        set { self["services"] = newValue.isEmpty ? nil : .object(newValue.mapValues(\.value)) }
    }

    /// `design`: "off", or the designer agents' object.
    public var designOff: Bool { self["design"] == .string("off") }

    private func list(_ key: String) -> [WireValue] {
        guard case .array(let a)? = self[key] else { return [] }
        return a
    }

    // MARK: Advanced

    /// The top-level keys a tab owns: everything else is the Advanced editor's.
    public static let tabKeys: Set<String> = [
        "policy", "checks", "services", "toolchains", "engines", "effort", "limits", "budget", "jira", "sla", "freeze",
        "ship", "review", "qa_targets", "evidence", "design", "compliance",
    ]

    /// The sections the Advanced editor holds: the other factory sections and any key this build doesn't know.
    public var advanced: [String: WireValue] { values.filter { !Self.tabKeys.contains($0.key) } }

    /// The same settings with the Advanced part replaced by `sections` (whose tab keys are ignored).
    public func replacingAdvanced(_ sections: [String: WireValue]) -> ProjectSettings {
        var next = values.filter { Self.tabKeys.contains($0.key) }
        for (key, value) in sections where !Self.tabKeys.contains(key) { next[key] = value }
        return ProjectSettings(values: next)
    }

    /// The Advanced part as text a person edits: JSON, its keys sorted, two spaces.
    public static func text(_ sections: [String: WireValue]) -> String {
        guard !sections.isEmpty else { return "{}" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(sections)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The Advanced text read back: one JSON object, else why not.
    public static func sections(_ text: String) -> Result<[String: WireValue], TextProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success([:]) }
        guard let value = try? JSONDecoder().decode(WireValue.self, from: Data(trimmed.utf8)) else {
            return .failure(TextProblem(words: "This isn't JSON Luna can read. Check the commas, quotes and brackets."))
        }
        guard case .object(let o) = value else { return .failure(TextProblem(words: "The text must be one object, its sections as keys.")) }
        let owned = o.keys.filter { tabKeys.contains($0) }.sorted()
        guard owned.isEmpty else { return .failure(TextProblem(words: "Set \(owned.joined(separator: ", ")) in its tab, not here.")) }
        return .success(o)
    }

    public struct TextProblem: Error, Equatable, Sendable { public let words: String }
}

/// An object of the settings kept whole: the fields Luna edits over the ones it doesn't.
public protocol SettingsRecord: Equatable, Sendable {
    var rest: [String: WireValue] { get set }
}

/// One of the repository's checks (`CheckSpec`).
public struct ProjectCheck: SettingsRecord, Identifiable {
    public var name: String
    public var run: String
    public var cwd: String?
    public var paths: [String]
    public var coverage: String?
    public var minutes: Double?
    public var secrets: [String]
    public var rest: [String: WireValue]
    public var id: String { name }

    public init(name: String = "", run: String = "", cwd: String? = nil, paths: [String] = [], coverage: String? = nil, minutes: Double? = nil, secrets: [String] = []) {
        (self.name, self.run, self.cwd, self.paths, self.coverage, self.minutes, self.secrets, self.rest) = (name, run, cwd, paths, coverage, minutes, secrets, [:])
    }

    init(_ value: WireValue) {
        var o: [String: WireValue] = if case .object(let x) = value { x } else { [:] }
        name = o.removeValue(forKey: "name")?.string ?? ""
        run = o.removeValue(forKey: "run")?.string ?? ""
        cwd = o.removeValue(forKey: "cwd")?.string
        paths = Wire.strings(o.removeValue(forKey: "paths"))
        coverage = o.removeValue(forKey: "coverage")?.string
        minutes = o.removeValue(forKey: "minutes")?.number
        secrets = Wire.strings(o.removeValue(forKey: "secrets"))
        rest = o
    }

    var value: WireValue {
        var o = rest
        o["name"] = .string(name)
        o["run"] = .string(run)
        o["cwd"] = Wire.text(cwd)
        o["paths"] = Wire.list(paths)
        o["coverage"] = Wire.text(coverage)
        o["minutes"] = minutes.map { .double($0) }
        o["secrets"] = Wire.list(secrets)
        return .object(o)
    }
}

/// A place the e2e stage may drive; `credential` is a reference (`env:NAME`), never a value.
public struct ProjectQaTarget: SettingsRecord, Identifiable {
    public var name: String
    public var url: String
    public var credential: String?
    public var reentrant: Bool?
    public var rest: [String: WireValue]
    public var id: String { name }

    public init(name: String = "", url: String = "", credential: String? = nil, reentrant: Bool? = nil) {
        (self.name, self.url, self.credential, self.reentrant, self.rest) = (name, url, credential, reentrant, [:])
    }

    init(_ value: WireValue) {
        var o: [String: WireValue] = if case .object(let x) = value { x } else { [:] }
        name = o.removeValue(forKey: "name")?.string ?? ""
        url = o.removeValue(forKey: "url")?.string ?? ""
        credential = o.removeValue(forKey: "credential")?.string
        reentrant = o.removeValue(forKey: "reentrant")?.bool
        rest = o
    }

    var value: WireValue {
        var o = rest
        o["name"] = .string(name)
        o["url"] = .string(url)
        o["credential"] = Wire.text(credential)
        o["reentrant"] = reentrant.map(WireValue.bool)
        return .object(o)
    }
}

/// A window in which the machine merges nothing.
public struct ProjectFreeze: SettingsRecord {
    public var from: String
    public var to: String
    public var reason: String
    public var rest: [String: WireValue]

    public init(from: String = "", to: String = "", reason: String = "") { (self.from, self.to, self.reason, self.rest) = (from, to, reason, [:]) }

    init(_ value: WireValue) {
        var o: [String: WireValue] = if case .object(let x) = value { x } else { [:] }
        from = o.removeValue(forKey: "from")?.string ?? ""
        to = o.removeValue(forKey: "to")?.string ?? ""
        reason = o.removeValue(forKey: "reason")?.string ?? ""
        rest = o
    }

    var value: WireValue {
        var o = rest
        o["from"] = .string(from)
        o["to"] = .string(to)
        o["reason"] = .string(reason)
        return .object(o)
    }
}

/// A service the repository's code needs beside it (`ServiceSpec`).
public struct ProjectService: SettingsRecord {
    public var image: String
    public var ready: String?
    public var env: [String: String]
    public var exports: [String: String]
    public var rest: [String: WireValue]

    public init(image: String = "", ready: String? = nil, env: [String: String] = [:], exports: [String: String] = [:]) {
        (self.image, self.ready, self.env, self.exports, self.rest) = (image, ready, env, exports, [:])
    }

    init(_ value: WireValue) {
        var o: [String: WireValue] = if case .object(let x) = value { x } else { [:] }
        image = o.removeValue(forKey: "image")?.string ?? ""
        ready = o.removeValue(forKey: "ready")?.string
        env = Wire.texts(o.removeValue(forKey: "env"))
        exports = Wire.texts(o.removeValue(forKey: "exports"))
        rest = o
    }

    var value: WireValue {
        var o = rest
        o["image"] = .string(image)
        o["ready"] = Wire.text(ready)
        o["env"] = env.isEmpty ? nil : .object(env.mapValues(WireValue.string))
        o["exports"] = exports.isEmpty ? nil : .object(exports.mapValues(WireValue.string))
        return .object(o)
    }

    /// "KEY=value" lines, as a person writes them.
    public static func lines(_ map: [String: String]) -> String { map.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") }
    public static func map(_ lines: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in lines.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { out[parts[0]] = parts[1] }
        }
        return out
    }
}

/// The small conversions the records share.
enum Wire {
    static func strings(_ v: WireValue?) -> [String] { if case .array(let a)? = v { a.compactMap(\.string) } else { [] } }
    static func texts(_ v: WireValue?) -> [String: String] { if case .object(let o)? = v { o.compactMapValues(\.string) } else { [:] } }
    static func text(_ s: String?) -> WireValue? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return .string(s)
    }
    static func list(_ a: [String]) -> WireValue? {
        let kept = a.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : .array(kept.map(WireValue.string))
    }
}

/// The values the tabs offer, as the machine's schema names them.
public enum ProjectChoices {
    /// The packs a repository may set an engine, effort or limits for: the machine's `PackId`s that are not decision
    /// packs. The machine answers for which engines a pack allows, in its issues on Save.
    public static let packs = [
                               "setup", "triage", "test_design", "plan", "code_map", "council_security", "council_second", "design_spec", "question_council",
                               "plan_fast", "test_design_fast", "implementing", "ui_design", "build_tests", "verifying", "e2e", "a11y_audit", "design_parity",
                               "evidence", "video_script", "recording", "video_qa", "video_fix", "ci_watch", "reviewing_memory", "pr_reply", "ticket_reply",
                               "loop_redirect", "fact_propose", "decompose", "reviewing", "review_security", "review_migration", "review_iac",
                               "review_second", "review_supply", "review_privacy", "review_patterns", "compliance_review", "docs_drift", "addressing",
                               "jira_intake", "eval_judge", "foreman", "ticket_chat", "change_exceptions", "access_review", "postmortem", "questionnaire",
                               "vuln_triage", "release_notes", "status_report"]
    public static let engines = ["claude:opus", "claude:sonnet", "claude:haiku", "codex:sol", "codex:luna", "openai:sol", "openai:luna", "jev"]
    public static let efforts = ["low", "medium", "high"]
    public static let regimes = ["soc2", "hipaa", "gdpr", "lgpd", "us_privacy"]
    public static let mergeMethods = ["squash", "merge", "rebase"]
    /// The machine's running states an SLA may time (`sla.stage`), with the board column each shows in.
    public static let runningStates: [(state: String, column: String)] = [
        ("setup", "Intake"), ("triage", "Triage"), ("test_design", "Plan"), ("implementing", "Build"), ("addressing", "Build"),
        ("verifying", "Verify"), ("e2e", "Verify"), ("delivering", "Verify"), ("ci_watch", "Verify"), ("reviewing", "Verify"),
        ("evidence", "Evidence"), ("shipping", "Ship"),
    ]
    /// Durations as the machine writes them, offered in the clocks' menus.
    public static let durations = ["off", "15m", "30m", "1h", "2h", "4h", "8h", "1d", "2d", "3d", "7d", "14d"]
}
