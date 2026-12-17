import SwiftUI
import LunaDesign

/// The model chip's list (docs/design/agents/agents-page.html#composer). Before
/// the first message a two-way switch at its top picks the harness; once the
/// session has started the harness is a line naming it. Each row says what the
/// model is for, in its CLI's words; effort is a step away, at the foot.
struct ModelPicker: View {
    var featureFlags: FeatureFlags = .shared
    @Environment(AgentInstalls.self) private var installs
    /// Each harness's models, as its CLI reports them.
    let models: [AgentKind: [AgentModel]]
    /// The harness is fixed once the session has started.
    let sessionStarted: Bool
    let kind: AgentKind
    let chosen: String?
    let onPick: (AgentKind, String?) -> Void
    /// The foot's link to the effort list, when the model takes a level.
    var effortLink: PopoverLink? = nil
    /// Once the session has started: a new session on the other harness.
    /// Without it the header names the harness alone.
    var onNewSession: ((AgentKind) -> Void)? = nil
    /// Favourites (Labs: Session tools): the starred keys (`ModelFavourites.key`), and a star clicked; nil draws no stars.
    var starred: [String] = []
    var onStar: ((String) -> Void)? = nil

    @State private var query = ""
    @State private var shown: AgentKind

    init(models: [AgentKind: [AgentModel]], sessionStarted: Bool, kind: AgentKind, chosen: String?,
         effortLink: PopoverLink? = nil, onNewSession: ((AgentKind) -> Void)? = nil,
         starred: [String] = [], onStar: ((String) -> Void)? = nil,
         onPick: @escaping (AgentKind, String?) -> Void) {
        self.models = models; self.sessionStarted = sessionStarted; self.kind = kind
        self.chosen = chosen; self.effortLink = effortLink; self.onNewSession = onNewSession; self.onPick = onPick
        self.starred = starred; self.onStar = onStar
        _shown = State(initialValue: kind)
    }

    struct Row: Identifiable, Equatable {
        let kind: AgentKind
        let model: AgentModel
        var id: String { "\(kind.rawValue)/\(model.id)" }
    }

    /// The rows for the search: a harness's name lists all its models;
    /// otherwise models match on id, name or what they resolve to.
    nonisolated static func rows(_ models: [AgentKind: [AgentModel]], harness: AgentKind, query: String, starred: [String] = []) -> [Row] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return ModelFavourites.ordered(models[harness] ?? [], kind: harness, starred: starred).map { Row(kind: harness, model: $0) } }
        return AgentKind.allCases.flatMap { kind -> [Row] in
            let all = ModelFavourites.ordered(models[kind] ?? [], kind: kind, starred: starred)
            if kind.displayName.lowercased().contains(q) || kind.rawValue.lowercased().contains(q) {
                return all.map { Row(kind: kind, model: $0) }
            }
            return all.filter { ModelFavourites.matches($0, query: q) }.map { Row(kind: kind, model: $0) }
        }
    }

    nonisolated static func move(_ index: Int, by step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + step) % count + count) % count
    }

    /// The search field's placeholder; a harness's name in it lists that harness's models.
    nonisolated static let prompt = "Search models"

    /// The other harness, which a new session can run.
    nonisolated static func other(_ kind: AgentKind) -> AgentKind {
        AgentKind.clis.first { $0 != kind } ?? .claudeCode
    }

    /// The header's link once the session has started.
    nonisolated static func newSessionLink(_ kind: AgentKind) -> String { "New \(other(kind).displayName) session…" }

    /// Under the harness switch, before the first message.
    nonisolated static let switchCaption = "A harness picks the CLI; it is fixed once the session starts. Its models list below, as in a session."

    nonisolated static func canSwitchHarness(sessionStarted: Bool) -> Bool { !sessionStarted }

    /// The list's rows: a model's id with its harness, its name, what it is
    /// for, and ⌘0… on the shown harness's own list.
    /// With `starred` given (`stars`), each row carries its star, and favourites sit under their own heading.
    nonisolated static func listRows(_ rows: [Row], kind: AgentKind, sessionStarted: Bool, searching: Bool,
                                     starred: [String] = [], stars: Bool = false) -> [PopoverListRow] {
        let anyStarred = stars && rows.contains { starred.contains($0.id) }
        return rows.enumerated().map { i, row in
            let detail = searching && row.kind != kind
                ? [row.kind.displayName, row.model.description].compactMap { $0 }.joined(separator: " · ")
                : row.model.description
            let on = starred.contains(row.id)
            return PopoverListRow(id: row.id, title: ModelNames.label(row.model), detail: detail,
                                  key: !searching && i < 10 ? i : nil,
                                  disabled: row.kind != kind && !canSwitchHarness(sessionStarted: sessionStarted),
                                  star: stars && row.model.id != "default" ? on : nil,
                                  section: anyStarred ? (on ? "Favourites" : "All") : nil)
        }
    }

    private var visible: [Row] { Self.rows(models, harness: shown, query: query, starred: starred) }

    var body: some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        PopoverList(title: nil,
                    rows: Self.listRows(visible, kind: kind, sessionStarted: sessionStarted, searching: searching,
                                        starred: starred, stars: onStar != nil),
                    chosen: "\(kind.rawValue)/\(chosen ?? "default")",
                    search: $query, searchPrompt: Self.prompt,
                    empty: searching ? "No matching models." : "Its models show once \(shown.displayName) has started once.",
                    width: 420, link: effortLink, onStar: onStar,
                    onPick: { id in
                        guard let row = visible.first(where: { $0.id == id }) else { return }
                        onPick(row.kind, row.model.id == "default" ? nil : row.model.id)
                    }) {
            harness
            Divider()
        }
    }

    /// Before the session: which CLI runs it. After: the one that does, and
    /// a way to a new session on the other.
    @ViewBuilder private var harness: some View {
        if Self.canSwitchHarness(sessionStarted: sessionStarted) {
            VStack(alignment: .leading, spacing: 8) {
                let more = featureFlags.isOn(.sessionsPro)
                ThemedSegments(segments: AgentKind.offered(opencode: more && installs.opencode).map {
                                   ThemedSegment(id: $0, label: $0.displayName, symbol: $0 == .opencode ? "chevron.left.forwardslash.chevron.right" : nil,
                                                 asset: $0.logo.isEmpty ? nil : $0.logo) },
                               selection: Binding(get: { shown }, set: { shown = $0; query = "" }), raised: true)
                Text(Self.switchCaption).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                if more, case let line = MoreAgents.line(installed: installs.installed), !line.isEmpty {
                    Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 12)
            // Which other CLIs this Mac has: asked as the switch shows, never polled.
            .task { if featureFlags.isOn(.sessionsPro) { await installs.refresh() } }
        } else {
            HStack(spacing: 8) {
                HarnessLogo(kind: kind, size: 14)
                Text(kind.displayName).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let onNewSession {
                    Button(Self.newSessionLink(kind)) { onNewSession(Self.other(kind)) }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                        .help("The harness is fixed for this session; a new one can run \(Self.other(kind).displayName).")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

/// A harness's logo, from thesvg.org (`Logo-claude`, `Logo-codex`); Apple's
/// runner has no logo file: its mark is the engine's tile with its SF Symbol.
struct HarnessLogo: View {
    let kind: AgentKind
    var size: CGFloat = 16
    var body: some View {
        if kind == .apple {
            HarnessMark(engine: .apple, size: size)
        } else if kind == .opencode {
            Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: size * 0.7, weight: .semibold))
                .frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Image(kind.logo).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}
