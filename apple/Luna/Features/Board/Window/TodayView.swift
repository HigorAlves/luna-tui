import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The Today mode, as the Luna UI Study's Today page draws it: what is not
/// planned by stage on the left; in the middle the week, the day's capacity
/// and its cards (now, later, earlier, no time); the timeline on the right.
/// A card dropped on a day of the week plans it there, on Not planned takes
/// it off its day; its stage stays.
struct TodayView<Timeline: View>: View {
    @Environment(IslandState.self) private var island
    @Environment(PomodoroEngine.self) private var pomodoro
    /// The board as filtered: the filter bar narrows all three panes.
    let board: Board
    let today: String
    @Binding var day: String
    let selected: UUID?
    let running: Set<UUID>
    /// Minutes past midnight now; the rows' now and later.
    var nowMinute: Int = TodayPlan.minute(of: Date())
    /// Plan my day's proposal, in minutes a block: lighter on the capacity bar until kept.
    var suggested: [Int] = []
    /// The card's one line about now (its run, what it waits for).
    let line: (BoardTask) -> String?
    let onSelect: (UUID) -> Void
    /// A card onto a day (nil takes it off its day), before another card on it or at the end.
    let onSchedule: (UUID, String?, UUID?) -> Void
    /// A template onto a day, or into Intake with none.
    var onDropTemplate: (UUID, String?) -> Void = { _, _ in }
    /// A title typed: onto the day, or into Intake with none.
    let onQuickAdd: (String, String?) -> Void
    /// A card picked up: the timeline previews it where it would land.
    var onDragStart: (UUID) -> Void = { _ in }
    /// The ritual the hour asks for (the study's morning and evening prompt), once a day.
    var prompt: BoardNavigator.Ritual? = nil
    var onRitual: (BoardNavigator.Ritual) -> Void = { _ in }
    /// "Not today": the prompt is put away until tomorrow.
    var onNotToday: (BoardNavigator.Ritual) -> Void = { _ in }
    @ViewBuilder let timeline: () -> Timeline

    @State private var adding = false
    @State private var text = ""
    @State private var addingIntake = false
    @State private var intakeText = ""
    @State private var targetedDay: String?
    @State private var unplanTargeted = false
    @FocusState private var addFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static var notPlannedWidth: CGFloat { 250 }

    var body: some View {
        HStack(spacing: 0) {
            notPlanned
                .frame(width: Self.notPlannedWidth)
            Divider()
            center
                .frame(maxWidth: .infinity)
            Divider()
            timeline()
        }
    }

    // MARK: - Not planned

    private var notPlanned: some View {
        let sections = TodayPlan.sections(board)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Not planned").font(.system(size: 13, weight: .semibold))
                Text("\(sections.reduce(0) { $0 + $1.tasks.count })").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { i, s in
                        Text(s.title.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(.tertiary)
                            .padding(.horizontal, 8).padding(.top, i == 0 ? 6 : 10).padding(.bottom, 2)
                        ForEach(s.tasks) { t in notPlannedRow(t, raised: s.stage == .plan).padding(.bottom, 2) }
                    }
                    if sections.isEmpty {
                        Text("Everything open is on a day.").font(.system(size: 12)).foregroundStyle(.secondary).padding(8)
                    }
                }
            }
            .scrollIndicators(.never)
            intakeRow
            Text("Drag onto a day above, or onto a time on the right.")
                .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(unplanTargeted ? SettingsTheme.accentWash.opacity(0.4) : .clear)
        .dropDestination(for: String.self) { items, _ in drop(items, on: nil, before: nil) } isTargeted: { unplanTargeted = $0 }
        .help("Drop a card here to take it off its day")
    }

    /// A Not planned card's chips, at most four: when it is due, how far
    /// its criteria go, what its pull request needs, its labels.
    struct MiniChip: Equatable {
        enum Tone: Equatable { case plain, warn, bad, good }
        let text: String
        var tone: Tone = .plain
        /// A label's palette index: its dot.
        var hue: Int? = nil
    }

    nonisolated static func chips(_ t: BoardTask, board: Board, now: Date = Date()) -> [MiniChip] {
        var out: [MiniChip] = []
        if board.settings.dueDates, let due = t.dueAt, let c = BoardLogic.dueChip(due, now: now) {
            out.append(MiniChip(text: c.text, tone: c.late ? .bad : .plain))
        }
        if !t.isDone, t.pullRequest?.checks == .failing { out.append(MiniChip(text: "Checks failing", tone: .bad)) }
        if !t.acceptance.isEmpty { out.append(MiniChip(text: "\(t.acceptance.count) criteria")) }
        if t.rolledCount > 0 { out.append(MiniChip(text: t.rolledCount == 1 ? "Rolled over" : "Rolled \(t.rolledCount)×", tone: .warn)) }
        out += t.labels.map { name in
            MiniChip(text: name, hue: board.labels.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.hue)
        }
        return Array(out.prefix(4))
    }

    /// A small card: priority, id, project and estimate; the title on two
    /// lines; its chips; its line about now. Enough to choose what to plan.
    private func notPlannedRow(_ t: BoardTask, raised: Bool) -> some View {
        let project = board.project(t.projectId)
        let chips = Self.chips(t, board: board)
        let now = line(t)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                PriorityGlyph(priority: t.effectivePriority)
                if let id = board.displayId(of: t) {
                    Text(id).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                }
                if let project {
                    Circle().fill(Color(hex: BoardPalette.hex(project.hue))).frame(width: 6, height: 6).help(project.name)
                }
                if t.kind == .bug { Image(systemName: t.kind.symbol).font(.system(size: 9)).foregroundStyle(.secondary).help(t.kind.label) }
                Spacer(minLength: 4)
                Text(t.estimateMinutes.map { BoardLogic.duration(minutes: $0) } ?? "No estimate")
                    .font(.system(size: 10.5)).monospacedDigit()
                    .foregroundStyle(t.estimateMinutes == nil ? .tertiary : .secondary)
            }
            Text(t.title).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !chips.isEmpty {
                WrapLayout(spacing: 4) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { _, c in miniChip(c) }
                }
            }
            if let now {
                Text(now).font(.system(size: 10.5)).foregroundStyle(SettingsTheme.accent).lineLimit(1)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised.opacity(raised ? 1 : 0.7), in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected == t.id ? SettingsTheme.accent : Color.primary.opacity(0.07), lineWidth: selected == t.id ? 1.5 : 1)
        }
        .contentShape(.rect)
        .onTapGesture { onSelect(t.id) }
        .onDrag { onDragStart(t.id); return NSItemProvider(object: t.id.uuidString as NSString) }
        .contextMenu {
            Button("Plan for today", systemImage: "sun.max") { onSchedule(t.id, today, nil) }
            if day != today { Button("Plan for this day", systemImage: "calendar") { onSchedule(t.id, day, nil) } }
        }
    }

    private func miniChip(_ c: MiniChip) -> some View {
        let ink: Color = switch c.tone {
        case .plain: .secondary
        case .warn: InspectorInk.approval
        case .bad: InspectorInk.removed
        case .good: InspectorInk.added
        }
        return HStack(spacing: 4) {
            if let hue = c.hue { Circle().fill(Color(hex: BoardPalette.hex(hue))).frame(width: 5, height: 5) }
            Text(c.text).lineLimit(1)
        }
        .font(.system(size: 10)).foregroundStyle(ink)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(c.tone == .plain ? Color.primary.opacity(0.05) : ink.opacity(0.12), in: Capsule())
    }

    // MARK: - The day

    private var center: some View {
        // The week's cards, grouped in one pass: the strip and the day read it.
        let week = TodayPlan.week(of: day)
        let byDay = TodayPlan.byDay(week, board: board, today: today)
        let tasks = byDay[day] ?? []
        let capacity = BoardLogic.capacity(of: tasks.filter { !$0.isDone }, board: board)
        let rows = TodayPlan.rows(tasks, day: day, isToday: day == today, nowMinute: nowMinute, running: running, snap: board.settings.snapMinutes)
        return VStack(alignment: .leading, spacing: 14) {
            if let prompt, day == today { ritualPrompt(prompt, left: tasks.filter { !$0.isDone }.count) }
            weekStrip(week, byDay: byDay)
            capacityMeter(capacity, tasks: tasks)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !rows.now.isEmpty {
                        heading("Now", accent: true)
                        ForEach(rows.now) { t in row(t, now: true) }
                    }
                    if !rows.later.isEmpty || !rows.untimed.isEmpty {
                        heading(day == today ? "Later today" : "Planned", accent: false).padding(.top, rows.now.isEmpty ? 0 : 4)
                        ForEach(rows.later) { t in row(t) }
                        ForEach(rows.untimed) { t in row(t, reorders: true) }
                    }
                    if !rows.earlier.isEmpty {
                        heading("Earlier today", accent: false).padding(.top, 4)
                        ForEach(rows.earlier) { t in row(t) }
                    }
                    if tasks.isEmpty, !adding {
                        Text("Nothing planned. Drag from Not planned, or add one.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                    addRow
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 18).padding(.top, 14)
    }

    private func weekStrip(_ week: [String], byDay: [String: [BoardTask]]) -> some View {
        HStack(spacing: 4) {
            stripArrow("chevron.left", help: "A week back") { day = BoardLogic.day(day, plus: -7) }
            ForEach(week, id: \.self) { d in dayCell(d, tasks: byDay[d] ?? []) }
            stripArrow("chevron.right", help: "A week ahead") { day = BoardLogic.day(day, plus: 7) }
            if !week.contains(today) {
                // Away from today's week: one click back.
                Button { withAnimation(Motion.select(reduceMotion)) { day = today } } label: {
                    Text("Today").font(.system(size: 11.5, weight: .medium)).foregroundStyle(SettingsTheme.accent)
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 7, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).help("Back to today")
            }
        }
    }

    private func stripArrow(_ symbol: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 24, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain).help(help)
    }

    private func dayCell(_ d: String, tasks: [BoardTask]) -> some View {
        let on = d == day
        let c = BoardLogic.capacity(of: tasks.filter { !$0.isDone }, board: board)
        let ink: Color = on ? SettingsTheme.accent : .secondary
        return Button {
            withAnimation(Motion.select(reduceMotion)) { day = d }
        } label: {
            VStack(spacing: 3) {
                Text(TodayPlan.weekday(d, today: today)).font(.system(size: 11, weight: on ? .semibold : .regular)).foregroundStyle(ink)
                Text(TodayPlan.dayNumber(d)).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(on ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.primary))
                Capsule().fill(Color.primary.opacity(0.08)).frame(width: 34, height: 3)
                    .overlay(alignment: .leading) {
                        Capsule().fill(c.over ? Color(hex: BotState.approval.hex) : SettingsTheme.accent).frame(width: 34 * c.fraction, height: 3)
                    }
            }
            .frame(maxWidth: .infinity).padding(.top, 6).padding(.bottom, 7)
            .background(on ? WindowChrome.raised : .clear, in: .rect(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(on || targetedDay == d ? SettingsTheme.accent : .clear, lineWidth: 1.5)
            }
            .opacity(TodayPlan.isWeekend(d) && !on ? 0.55 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(c.limit > 0 || c.planned > 0 ? c.line : "Nothing planned")
        .dropDestination(for: String.self) { items, _ in drop(items, on: d, before: nil) } isTargeted: { on in targetedDay = on ? d : (targetedDay == d ? nil : targetedDay) }
    }

    private func capacityMeter(_ c: BoardLogic.Capacity, tasks: [BoardTask]) -> some View {
        let segments = TodayPlan.segments(tasks, board: board)
        let proposed = day == today ? suggested : []
        let total = max(c.limit, c.planned + proposed.reduce(0, +), 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(c.line).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                Spacer()
                if let free = TodayPlan.free(c) {
                    Text(free).font(.system(size: 11)).monospacedDigit()
                        .foregroundStyle(c.over ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary))
                }
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    let gaps = CGFloat(segments.count + proposed.count) * 2
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, m in
                        Rectangle().fill(c.over ? Color(hex: BotState.approval.hex) : SettingsTheme.accent)
                            .frame(width: max(2, (g.size.width - gaps) * CGFloat(m) / CGFloat(total)))
                    }
                    // Plan my day's blocks, lighter until kept.
                    ForEach(Array(proposed.enumerated()), id: \.offset) { _, m in
                        Rectangle().fill(SettingsTheme.accent.opacity(0.45))
                            .frame(width: max(2, (g.size.width - gaps) * CGFloat(m) / CGFloat(total)))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 6)
            .background(Color.primary.opacity(0.07))
            .clipShape(Capsule())
        }
        .help("Estimated work planned this day, against your workday (Settings → Harness → Tickets & Planner)")
    }

    /// "Good morning. Plan the day?" or "Wrap up?": the hour's ritual, with Not today.
    private func ritualPrompt(_ r: BoardNavigator.Ritual, left: Int) -> some View {
        HStack(spacing: 12) {
            BuddyPreviewView(buddy: island.buddySettings.buddy, state: .idle).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(r == .planning ? "Good morning. Plan the day?" : left == 0 ? "Wrap up? Nothing is left." : "Wrap up? \(left) left.")
                    .font(.system(size: 13, weight: .semibold))
                Text(r == .planning ? "Review yesterday, choose today, fit the week, timebox." : "What you did, what's left, tomorrow.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Not today") { onNotToday(r) }.buttonStyle(InspectorButtonStyle(tone: .plain))
            Button(r == .planning ? "Plan the day" : "Shut down") { onRitual(r) }.buttonStyle(InspectorButtonStyle(tone: .primary))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(SettingsTheme.accent.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.accent.opacity(0.25)))
    }

    private func heading(_ title: String, accent: Bool) -> some View {
        Text(title.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6)
            .foregroundStyle(accent ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.tertiary))
    }

    /// A card on the day: its time, title, one line, its stage; Focus on the one under way.
    private func row(_ t: BoardTask, now: Bool = false, reorders: Bool = false) -> some View {
        let time = TodayPlan.timeRange(t, on: day, snap: board.settings.snapMinutes)
        let working = running.contains(t.id)
        var meta = [board.displayId(of: t), line(t)].compactMap { $0 }
        if time == nil, let m = t.estimateMinutes { meta.append(BoardLogic.duration(minutes: m)) }
        let ring: Color = selected == t.id ? SettingsTheme.accent : working || now ? Color(hex: BotState.working.hex) : Color.primary.opacity(0.07)
        return HStack(spacing: 10) {
            Text(time ?? "No time").font(.system(size: 11.5)).monospacedDigit()
                .foregroundStyle(time == nil ? .tertiary : .secondary)
                .lineLimit(1)
                // One width for every row, so the titles line up: "14:00 – 14:45" at 11.5 pt.
                .frame(width: 86, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(.system(size: 13, weight: .medium)).lineLimit(1).strikethrough(t.isDone)
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            StagePill(stage: BoardLogic.stage(of: t))
            if now, !t.isDone {
                Button { pomodoro.startFocus(task: t.id) } label: {
                    Label("Focus", systemImage: "stopwatch").font(.system(size: 12))
                        .padding(.horizontal, 9).frame(height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("A Pomodoro focus on this task")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(WindowChrome.raised.opacity(time == nil || t.isDone ? 0.6 : 1), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(ring, lineWidth: selected == t.id || working || now ? 1.5 : 1)
        }
        .opacity(t.isDone ? 0.6 : 1)
        .contentShape(.rect)
        .onTapGesture { onSelect(t.id) }
        .onDrag { onDragStart(t.id); return NSItemProvider(object: t.id.uuidString as NSString) }
        .contextMenu {
            Button("Open", systemImage: "sidebar.trailing") { onSelect(t.id) }
            Button("Take off this day", systemImage: "calendar.badge.minus") { onSchedule(t.id, nil, nil) }
        }
        // A card with no time drops before another to set the day's order.
        .dropDestination(for: String.self) { items, _ in
            guard reorders else { return false }
            return drop(items, on: day, before: t.id)
        }
    }

    /// A card or a template dropped: onto a day (nil: off its day, into Intake for a template), before a card or at the end.
    private func drop(_ items: [String], on target: String?, before: UUID?) -> Bool {
        guard let s = items.first else { return false }
        if let tpl = BoardColumnView<EmptyView>.template(s) { onDropTemplate(tpl, target); return true }
        guard let id = UUID(uuidString: s), id != before else { return false }
        onSchedule(id, target, before)
        return true
    }

    /// Quick add into Intake, under Not planned.
    @ViewBuilder private var intakeRow: some View {
        if addingIntake {
            TextField("Add to Intake  #label =30m", text: $intakeText)
                .textFieldStyle(.plain).font(.system(size: 12)).focused($addFocused)
                .padding(.horizontal, 10).frame(height: 30)
                .background(WindowChrome.raised, in: .rect(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.accent))
                .onSubmit {
                    let t = intakeText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { onQuickAdd(t, nil) }
                    intakeText = ""
                }
                .onKeyPress(.escape) { addingIntake = false; intakeText = ""; return .handled }
                .onAppear { addFocused = true }
        } else {
            Button { addingIntake = true } label: {
                Label("Add to Intake", systemImage: "plus").font(.system(size: 12)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 6).padding(.vertical, 4).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var addRow: some View {
        if adding {
            TextField(day == today ? "Add to today  #label =30m" : "Add to this day  #label =30m", text: $text)
                .textFieldStyle(.plain).font(.system(size: 12)).focused($addFocused)
                .padding(.horizontal, 10).frame(height: 32)
                .background(WindowChrome.raised, in: .rect(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.accent))
                .onSubmit {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { onQuickAdd(t, day) }
                    text = ""
                }
                .onKeyPress(.escape) { adding = false; text = ""; return .handled }
                .onAppear { addFocused = true }
        } else {
            Button { adding = true } label: {
                Label(day == today ? "Add to today" : "Add to this day", systemImage: "plus")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 4).padding(.vertical, 4).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// A card's stage, small and grey: Today's rows and the timeline's blocks.
struct StagePill: View {
    let stage: BoardStage
    var body: some View {
        Text(stage.name).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.primary.opacity(0.05), in: Capsule())
    }
}
