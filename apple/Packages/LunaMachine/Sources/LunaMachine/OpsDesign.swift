import Foundation

/// What `POST /design/spec` and `/design/audit` answer. The machine keeps nothing of it.
public struct DesignReport: Decodable, Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public let text: String
        public var detail: String?
    }
    public struct Section: Equatable, Sendable, Identifiable {
        public let title: String
        public let lines: [Line]
        public var id: String { title }
    }

    private struct Finding: Decodable, Equatable {
        let severity, title, body: String
        let fix: String?
        enum CodingKeys: String, CodingKey { case severity, title, body, fix = "suggested_fix" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            severity = OpsText.line(c.lenient(.severity) ?? "", max: 40)
            title = OpsText.line(try c.decode(String.self, forKey: .title))
            body = OpsText.block(c.lenient(.body) ?? "")
            fix = c.lenient(String.self, .fix).flatMap { $0.isEmpty ? nil : OpsText.block($0) }
        }
    }
    private struct Spec: Decodable, Equatable {
        struct Frame: Decodable, Equatable {
            struct Viewport: Decodable, Equatable { let width, height: Int }
            struct State: Decodable, Equatable {
                struct Suggestion: Decodable, Equatable { let note: String }
                let state: String
                let nodeId: String?
                let suggestion: Suggestion?
                enum CodingKeys: String, CodingKey { case state, nodeId, suggestion }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    state = OpsText.line(c.lenient(.state) ?? "", max: 40)
                    nodeId = c.lenient(.nodeId)
                    suggestion = c.lenient(.suggestion)
                }
                /// A pattern for a state the file lacks is a suggestion, never the design.
                var line: String {
                    if nodeId != nil { return "\(state): designed" }
                    return "\(state): not in the file" + (suggestion.map { "; a suggestion: \(OpsText.line($0.note))" } ?? "")
                }
            }
            let id, name: String
            let viewport: Viewport?
            let states: [State]
            enum CodingKeys: String, CodingKey { case id, name, viewport, states }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = OpsText.line(c.lenient(.id) ?? "", max: 40)
                name = OpsText.line(c.lenient(.name) ?? "", max: 120)
                viewport = c.lenient(.viewport)
                states = c.list(.states)
            }
        }
        struct Token: Decodable, Equatable { let name, value: String }
        struct Component: Decodable, Equatable { let name: String }
        struct Note: Decodable, Equatable { let frame, note: String }
        struct Tokens: Decodable, Equatable {
            let groups: [(name: String, tokens: [Token])]
            enum CodingKeys: String, CodingKey { case color, type, spacing, radius }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                groups = [("Color", c.list(.color)), ("Type", c.list(.type)), ("Spacing", c.list(.spacing)), ("Radius", c.list(.radius))]
            }
            init() { groups = [] }
            static func == (a: Tokens, b: Tokens) -> Bool { a.groups.map(\.tokens) == b.groups.map(\.tokens) }
        }
        let frames: [Frame]
        let tokens: Tokens
        let components: [Component]
        let notes: [Note]
        let missing: [String]
        enum CodingKeys: String, CodingKey { case frames, tokens, components, a11yNotes, missing }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            frames = c.list(.frames)
            tokens = c.lenient(.tokens) ?? Tokens()
            components = c.list(.components)
            notes = c.list(.a11yNotes)
            missing = c.list(.missing)
        }
    }
    private enum Body: Equatable {
        case spec(Spec)
        case audit(target: String, level: String, mode: String, findings: [Finding], notes: [String])
    }
    private let body: Body

    enum CodingKeys: String, CodingKey { case kind, spec, target, level, mode, findings, notes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "spec": body = .spec(try c.decode(Spec.self, forKey: .spec))
        case "audit":
            body = .audit(target: OpsText.line(c.lenient(.target) ?? "", max: 80), level: OpsText.line(c.lenient(.level) ?? "", max: 10),
                          mode: OpsText.line(c.lenient(.mode) ?? "", max: 20), findings: c.list(.findings), notes: c.list(String.self, .notes).map { OpsText.line($0) })
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "a report of another kind")
        }
    }

    public var title: String {
        switch body {
        case .spec(let spec): "Design spec · \(OpsText.count(spec.frames.count, "frame"))"
        case .audit(let target, let level, let mode, _, _): "Accessibility audit of \(target) · WCAG 2.2 \(level), \(mode)"
        }
    }

    public var summary: String {
        switch body {
        case .spec(let spec): spec.missing.isEmpty ? "Nothing missing" : OpsText.count(spec.missing.count, "state") + " missing"
        case .audit(_, _, _, let findings, _): findings.isEmpty ? "No finding" : OpsText.count(findings.count, "finding")
        }
    }

    private static let levels = [("blocker", "Blocker"), ("should_fix", "Should fix"), ("nit", "Nit")]

    public var sections: [Section] {
        switch body {
        case .audit(_, _, _, let findings, let notes):
            let known = Self.levels.map { key, title in Section(title: title, lines: findings.filter { $0.severity == key }.map(Self.line)) }
            let other = findings.filter { f in !Self.levels.contains { $0.0 == f.severity } }
            return (known + [Section(title: "Other", lines: other.map(Self.line)), Section(title: "Notes", lines: notes.map { Line(text: $0) })]).filter { !$0.lines.isEmpty }
        case .spec(let spec):
            var out = spec.frames.map { f in
                Section(title: "\(f.name) (\(f.id))" + (f.viewport.map { " \($0.width) × \($0.height)" } ?? ""), lines: f.states.map { Line(text: $0.line) })
            }
            out += spec.tokens.groups.map { g in Section(title: "\(g.name) tokens", lines: g.tokens.map { Line(text: OpsText.line("\($0.name): \($0.value)")) }) }
            out.append(Section(title: "Components", lines: spec.components.map { Line(text: OpsText.line($0.name)) }))
            out.append(Section(title: "Accessibility notes", lines: spec.notes.map { Line(text: OpsText.line("\($0.frame): \($0.note)")) }))
            out.append(Section(title: "Missing", lines: spec.missing.map { Line(text: OpsText.line($0)) }))
            return out.enumerated().filter { $0.offset < spec.frames.count || !$0.element.lines.isEmpty }.map(\.element)
        }
    }

    private static func line(_ f: Finding) -> Line {
        let detail = [f.body, f.fix.map { "Fix: \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        return Line(text: f.title, detail: detail.isEmpty ? nil : detail)
    }

    /// The ticket made of it; `link` is the Figma link it was asked with, so the machine finds the design again.
    public func ticket(link: String?) -> (title: String, description: String) {
        switch body {
        case .audit(let target, let level, let mode, let findings, _):
            var text = "Fix what the accessibility audit of \(target) found (WCAG 2.2 \(level), \(mode)).\n\nFindings:\n"
            for f in findings {
                text += "- [\(f.severity)] \(f.title)\n"
                if !f.body.isEmpty { text += "  \(f.body)\n" }
                if let fix = f.fix { text += "  Fix: \(fix)\n" }
            }
            return ("Fix accessibility of \(target)", text)
        case .spec(let spec):
            var text = "Build this from the design: \(link ?? "")\n"
            if !spec.frames.isEmpty { text += "\nFrames:\n" + spec.frames.map { "- \($0.name) (\($0.id))\n" }.joined() }
            return (spec.frames.first.map { "Build \($0.name) from the design" } ?? "Build from the design", text)
        }
    }
}

extension MachineClient {
    /// The ticket a report becomes, made once whatever is retried. Its id.
    public func makeTicket(of report: DesignReport, link: String?, repo: OpsRepo?, id: String = UUID().uuidString.lowercased()) async throws -> String {
        struct Made: Decodable { let id: String }
        let text = report.ticket(link: link)
        let draft = TicketDraft(id: id, title: text.title, description: text.description, criteria: [])
        guard case .object(var body) = try WireValue(encoding: draft) else { throw MachineError.unsendable }
        if let repo { body.merge(repo.body(folderKey: "repoPath")) { $1 } }
        let made: Made = try await send("POST", TicketPaths.all, body: body, .key(id), accept: [200, 201], wait: Self.writeTimeout)
        return made.id
    }
}
