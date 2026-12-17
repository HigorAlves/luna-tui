import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The task's Timeline as the Luna UI Study's TaskTimeline and TaskInspectorTimeline draw it: stage by stage, who moved it,
/// the machine's own words for each entry, amber bands for the time it waited on you and red lines for a move back.

/// "Stages only" folds each stage to its header; "Everything" lists each entry.
enum TaskTimelineMode: String, Hashable { case stages, everything }

/// Whose mark a ticket's history draws for an actor, read off the machine's `actor {kind, name, engine?}` in one place.
enum TaskActorMark: Equatable {
    /// Claude Code, Codex, Apple Intelligence or OpenCode: its logo as Sessions draws it (`HarnessLogo`).
    case harness(AgentKind)
    /// The Luna machine and its system lines: Luna's own icon.
    case luna
    /// GitHub, Jira or Slack as the one who did it: its glyph on its brand tile, as Settings draws it.
    case integration(SettingsPane)
    /// A person: their initials.
    case person
    /// An agent nobody named: a neutral glyph.
    case agent

    nonisolated static func of(_ actor: TaskTimeline.Actor) -> TaskActorMark {
        if actor.kind == .person { return .person }
        if let engine = actor.engine?.split(separator: ":").first.map({ String($0).lowercased() }), let kind = harness(engine) { return .harness(kind) }
        let name = actor.name.lowercased().filter(\.isLetter)
        if let kind = harness(name) { return .harness(kind) }
        switch name {
        case "github": return .integration(.machineGitHub)
        case "jira": return .integration(.machineJira)
        case "slack": return .integration(.machineSlack)
        case "luna", "lunamachine": return .luna
        default: return actor.kind == .agent ? .agent : .luna
        }
    }

    /// An engine's prefix ("claude" of "claude:opus") or a name squeezed to its letters ("claudecode").
    private nonisolated static func harness(_ word: String) -> AgentKind? {
        switch word {
        case "claude", "claudecode": .claudeCode
        case "codex": .codex
        case "apple", "appleintelligence": .apple
        case "opencode": .opencode
        default: nil
        }
    }
}

/// Who did it: the harness's logo, Luna's icon, the integration's tile, an agent's neutral glyph, or the person's initials on the accent.
struct TaskAvatar: View {
    @Environment(IslandState.self) private var island
    let actor: TaskTimeline.Actor
    var size: CGFloat = 16

    nonisolated static func initials(_ name: String = NSFullUserName()) -> String {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "Y" : letters
    }

    var body: some View {
        Group {
            switch TaskActorMark.of(actor) {
            case .harness(let kind): HarnessLogo(kind: kind, size: size)
            // The app icon's art keeps macOS's margin round its squircle (a fifth of the canvas): grown back to the frame.
            case .luna: Image(island.appIcon.assetName).resizable().scaledToFit().scaleEffect(1.22)
            case .integration(let pane): if let brand = pane.brand { BrandTile(glyph: brand.glyph, colorHex: brand.colorHex, size: size) }
            case .person: disc(Text(Self.initials()).font(.system(size: size * 0.5, weight: .bold)), SettingsTheme.accent)
            case .agent: disc(Image(systemName: "sparkle").font(.system(size: size * 0.55, weight: .semibold)), Color.secondary.opacity(0.7))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func disc(_ content: some View, _ fill: Color) -> some View {
        content.foregroundStyle(.white).frame(width: size, height: size).background(fill, in: Circle())
    }
}

/// A stage's disc: its symbol in a ring, the current one ringed in the working colour, a stage not reached faint.
struct TaskStageDisc: View {
    let stage: String
    var current = false
    var size: CGFloat = 23

    var body: some View {
        Image(systemName: BoardStage.allCases.first { $0.name == stage }?.symbol ?? "circle").font(.system(size: size * 0.45))
            .foregroundStyle(current ? InspectorInk.working : Color.secondary)
            .frame(width: size, height: size)
            .background(WindowChrome.raised, in: Circle())
            .overlay(Circle().strokeBorder(current ? Color(hex: BotState.working.hex) : Color.primary.opacity(0.18), lineWidth: current ? 1.5 : 1))
            .accessibilityHidden(true)
    }
}

/// The full page's Timeline tab.
struct TaskTimelineBody: View {
    let timeline: TaskTimeline?
    @Binding var view: TaskTimelineMode
    var problem: String?
    var calendar: Calendar = .current

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Spacer()
                ThemedSegments(segments: [.init(id: TaskTimelineMode.stages, label: "Stages only"), .init(id: .everything, label: "Everything")], selection: $view, raised: true)
                    .frame(width: 210, height: 24)
            }
            if let timeline {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(timeline.stages.enumerated()), id: \.element.id) { i, stage in
                        TaskStageBlock(stage: stage, everything: view == .everything, last: i == timeline.stages.count - 1 && timeline.next == nil, calendar: calendar)
                    }
                    if let next = timeline.next { TaskNextRow(next: next, after: Array(TaskJourney.stages.drop { $0 != next.stage }.dropFirst())) }
                }
            } else {
                Text(problem ?? "Reading…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

/// One stage: its header (name, from → to, how long, who moved it) and, in Everything, its entries.
struct TaskStageBlock: View {
    let stage: TaskTimeline.Stage
    let everything: Bool
    var last = false
    /// The inspector: the start's day at the right instead of the range and who moved it, as TaskInspectorTimeline draws it.
    var narrow = false
    var calendar: Calendar = .current

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                TaskStageDisc(stage: stage.stage, current: stage.current)
                if !last { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(stage.stage).font(.system(size: 13, weight: .semibold))
                    if !narrow { Text(TaskTimes.range(stage.start, stage.end, calendar: calendar) ?? "").font(.system(size: 11)).foregroundStyle(.secondary) }
                    InspectorPill(text: pill, fill: stage.current ? Color(hex: BotState.working.hex).opacity(0.15) : Color.primary.opacity(0.06),
                                  ink: stage.current ? InspectorInk.working : Color.primary.opacity(0.75), size: 11, weight: .semibold, vertical: 1, horizontal: 7, radius: 9)
                    if !everything, stage.waitingOnYouMs > 0 {
                        InspectorPill(text: "\(TaskTimes.span(stage.waitingOnYouMs)) waiting on you", fill: Color(hex: BotState.approval.hex).opacity(0.18), ink: InspectorInk.waitingLine, size: 10.5, weight: .semibold, vertical: 1, horizontal: 7, radius: 9)
                    }
                    Spacer(minLength: 8)
                    if narrow {
                        Text(TaskTimes.day(stage.start, calendar: calendar) ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    } else {
                        TaskAvatar(actor: stage.by, size: 14)
                        Text(Self.by(stage.by)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(minHeight: 23)
                if let summary = stage.summary, !everything {
                    HStack(spacing: 6) {
                        TaskAvatar(actor: summary.actor, size: 14)
                        Text(summary.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if everything || stage.current {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(stage.entries.enumerated()), id: \.element.id) { i, entry in
                            TaskEntryRow(entry: entry, live: stage.current && i == stage.entries.count - 1 && [.phase, .runStarted].contains(entry.kind), calendar: calendar)
                        }
                    }
                }
            }
            .padding(.bottom, last ? 0 : 14)
        }
    }

    /// "28m", and "18m of 4h" while it counts against a limit.
    private var pill: String { stage.limitMs.map { "\(TaskTimes.span(stage.durationMs)) of \(TaskTimes.span($0))" } ?? TaskTimes.span(stage.durationMs) }

    nonisolated static func by(_ actor: TaskTimeline.Actor) -> String {
        if let how = actor.how { return how.hasPrefix("your") ? how : "\(how) by \(actor.name.isEmpty ? "the Harness" : actor.name)" }
        return actor.name.isEmpty ? "by the Harness" : "by \(actor.name)"
    }
}

/// One entry: when, who, and the machine's words; a wait is a band, a move back is red.
struct TaskEntryRow: View {
    let entry: TaskTimeline.Entry
    var live = false
    var calendar: Calendar = .current

    var body: some View {
        if entry.kind == .waitingOnYou || entry.kind == .waitingForStart {
            HStack {
                InspectorPill(text: entry.text, fill: entry.kind == .waitingOnYou ? Color(hex: BotState.approval.hex).opacity(0.18) : Color.primary.opacity(0.07),
                              ink: entry.kind == .waitingOnYou ? InspectorInk.waitingLine : Color.secondary, size: 11, weight: .semibold, vertical: 3, horizontal: 9, radius: 7)
                Spacer(minLength: 0)
            }
            .padding(.leading, 50)
            .accessibilityLabel(entry.text)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(live ? "now" : TaskTimes.hour(entry.at, calendar: calendar) ?? "").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                TaskAvatar(actor: entry.actor).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.text)
                        .font(.system(size: 12.5, weight: live ? .semibold : .regular))
                        .foregroundStyle(entry.tone == .back ? InspectorInk.removed : live ? InspectorInk.working : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let quote = Self.quote(entry) { TaskQuote(text: quote, tone: entry.tone) }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

extension TaskEntryRow {
    /// What was said under the row, when the row's own words don't already carry it.
    nonisolated static func quote(_ entry: TaskTimeline.Entry) -> String? {
        guard let quote = entry.quote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty, !entry.text.contains(quote) else { return nil }
        return quote
    }
}

/// A comment, a send-back's reason or a note: 12 pt, a 2 pt rule at its left, two lines until you open it.
struct TaskQuote: View {
    let text: String
    var tone: TaskTimeline.Tone = .normal
    @State private var open = false

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(open ? nil : 2).fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 8)
            .overlay(alignment: .leading) { Rectangle().fill(tone == .back ? InspectorInk.removed.opacity(0.6) : Color.primary.opacity(0.2)).frame(width: 2) }
            .contentShape(.rect).onTapGesture { open.toggle() }
            .help(open ? "Fold it" : "Read it whole")
    }
}

/// "Next: Verify · when the pull request is found" and what comes after.
struct TaskNextRow: View {
    let next: TaskTimeline.Next
    let after: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TaskStageDisc(stage: next.stage, size: 23).opacity(0.7)
                Text("Next: \(next.stage)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 8)
                Text(next.when).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
            }
            // The stages after it, as ghosts.
            if !after.isEmpty {
                HStack(spacing: 10) {
                    TaskStageDisc(stage: after[0], size: 23).opacity(0.4)
                    Text(after.joined(separator: " · ")).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.tertiary).lineLimit(1)
                }
                .accessibilityLabel("Then \(after.joined(separator: ", "))")
            }
        }
    }
}

/// The full page's rail on the Timeline tab: where the time went, by stage, the clocks.
struct TaskTimeRail: View {
    let timeline: TaskTimeline
    let clocks: [(String, String)]

    var body: some View {
        let went = TaskTimeWent(timeline.totals)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Where the time went").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(went.wall).font(.system(size: 20, weight: .bold))
                    Text("since \(TaskTimes.day(timeline.since) ?? "")").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                TaskTimeBar(parts: went.parts, height: 8)
                VStack(spacing: 5) {
                    ForEach(went.parts, id: \.kind) { part in
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2).fill(TaskTimeInk.color(part.kind)).frame(width: 8, height: 8)
                            Text(TaskTimeInk.name(part.kind)).font(.system(size: 12))
                            Spacer()
                            Text(part.time).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
                    }
                }
            }
            Divider().opacity(0.5)
            VStack(alignment: .leading, spacing: 6) {
                Text("By stage").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(TaskTimeWent.byStage(timeline), id: \.stage) { row in
                    HStack(spacing: 8) {
                        Text(row.stage).font(.system(size: 12)).frame(width: 66, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.07))
                                Capsule().fill(TaskTimeInk.color(.waitingForStart)).frame(width: max(2, g.size.width * row.share))
                                if row.waitingOnYouMs > 0 { Capsule().fill(TaskTimeInk.color(.onYou)).frame(width: max(2, g.size.width * row.share * Double(row.waitingOnYouMs) / Double(max(1, row.ms)))) }
                            }
                        }
                        .frame(height: 5)
                        Text(row.time).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit().frame(width: 58, alignment: .trailing).lineLimit(1)
                    }
                }
            }
            Divider().opacity(0.5)
            VStack(alignment: .leading, spacing: 2) {
                Text("Clocks").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
                ForEach(clocks, id: \.0) { clock in TaskRailRow(key: clock.0) { Text(clock.1) } }
            }
        }
    }
}

/// The four parts of the wall clock as one bar.
struct TaskTimeBar: View {
    let parts: [TaskTimeWent.Part]
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(parts, id: \.kind) { part in Rectangle().fill(TaskTimeInk.color(part.kind)).frame(width: max(2, g.size.width * part.share)) }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The study's colours for the four: agents the working blue, on you the waiting amber, waiting for Start and not triaged greys.
enum TaskTimeInk {
    static func color(_ kind: TaskTimeWent.Kind) -> Color {
        switch kind {
        case .agents: Color(hex: BotState.working.hex)
        case .onYou: Color(hex: BotState.approval.hex)
        case .waitingForStart: Color(hex: "#A9A9B4")
        case .notTriaged: Color(hex: "#D5D5DC")
        }
    }

    static func name(_ kind: TaskTimeWent.Kind) -> String {
        switch kind {
        case .agents: "Agents working"
        case .onYou: "Waiting on you"
        case .waitingForStart: "Waiting for Start"
        case .notTriaged: "Not yet triaged"
        }
    }
}

/// The inspector's Timeline: the summary row with the bar and its legend, then the vertical timeline.
struct TaskInspectorTimeline: View {
    let timeline: TaskTimeline?
    @Binding var view: TaskTimelineMode
    var problem: String?
    let onOpenPage: (() -> Void)?
    var calendar: Calendar = .current

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let timeline {
                let went = TaskTimeWent(timeline.totals)
                HStack(alignment: .firstTextBaseline) {
                    Text(went.wall).font(.system(size: 12.5, weight: .bold))
                    Text("since \(TaskTimes.day(timeline.since, calendar: calendar) ?? "")").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    ThemedSegments(segments: [.init(id: TaskTimelineMode.stages, label: "Stages"), .init(id: .everything, label: "Everything")], selection: $view, raised: true)
                        .frame(width: 190, height: 22)
                }
                TaskTimeBar(parts: went.parts)
                HStack(spacing: 10) {
                    ForEach(went.parts, id: \.kind) { part in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5).fill(TaskTimeInk.color(part.kind)).frame(width: 6, height: 6)
                            Text("\(TaskTimeInk.legend(part.kind)) \(part.time)").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(timeline.stages.enumerated()), id: \.element.id) { i, stage in
                        TaskStageBlock(stage: stage, everything: view == .everything, last: i == timeline.stages.count - 1 && timeline.next == nil, narrow: true, calendar: calendar)
                    }
                    if let next = timeline.next { TaskNextRow(next: next, after: Array(TaskJourney.stages.drop { $0 != next.stage }.dropFirst())) }
                }
                .padding(.top, 6)
                if let onOpenPage {
                    Button { onOpenPage() } label: { Text("Every event, with times: Open full page ⤢") }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent).padding(.top, 6)
                }
            } else {
                Text(problem ?? "Reading…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

extension TaskTimeInk {
    /// The legend's short names: "agents 53m".
    static func legend(_ kind: TaskTimeWent.Kind) -> String {
        switch kind {
        case .agents: "agents"
        case .onYou: "on you"
        case .waitingForStart: "waiting for Start"
        case .notTriaged: "not triaged"
        }
    }
}
