import SwiftUI
import LunaDesign

/// Before a focus (docs/design/island/island-redesign.html, "Focus" · before):
/// the length, FOCUS ON today's approved tickets most pressing first, an
/// agent beside you on another ticket (off until switched on), Start focus,
/// Quiet focus and where this focus sits in the cycle.
struct FocusBeforeCard: View {
    var state: IslandState
    var engine: PomodoroEngine
    var session: FocusSession
    var board: BoardStore
    @State private var picking = false
    @State private var pickingPair = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let b = board.board
        let today = board.today
        let ticket = FocusPick.ticket(chosen: session.chosenTicket, board: b, today: today)
        let pairs = session.pairs(board: b, today: today, focus: ticket?.id)
        let pair = FocusPick.pair(chosen: session.chosenPair, candidates: pairs)
        FocusCard {
            HStack(spacing: 14) {
                CountdownRing(progress: 0, phase: .focus, display: PomodoroEngine.clock(engine.config.duration(of: .focus) ?? 1500),
                              isRunning: true, diameter: 60, lineWidth: 5, timeSize: 14, showsLabel: false)
                    .frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 5) {
                    if let block = session.offered, block.day == today {
                        FocusLabel("FOCUS BLOCK · \(FocusBeforeCard.range(block))", ink: NotchInk.text(NotchInk.focus))
                    } else {
                        FocusLabel("FOCUS ON")
                    }
                    ticketRow(ticket, board: b)
                }
            }
            if let pair {
                pairRow(pair, board: b, count: pairs.count)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                NotchButton("Start focus", kind: .tinted(NotchInk.focus, darkInk: false), key: "↩") {
                    session.startFocus(board: b, today: today)
                }
                Button { session.setQuiet(!state.focusRules.quiet) } label: {
                    FocusToken(state.focusRules.quiet ? "Quiet focus on" : "Quiet focus off")
                }
                .buttonStyle(.plain)
                .help("Quiet focus holds approvals and questions until your break, except what Settings → Focus lets through")
                Spacer(minLength: 0)
                FocusPips(total: engine.pipsInCycle, done: engine.pipIndex)
                Text(FocusWords.cycle(index: engine.pipIndex, of: engine.pipsInCycle))
                    .font(.system(size: 10.5)).foregroundStyle(NotchInk.tertiary)
            }
        }
        .overlay(alignment: .topLeading) {
            if picking { picker(b, today: today, chosen: ticket?.id).offset(x: 86, y: 52) }
            if pickingPair { pairPicker(pairs, board: b, chosen: pair?.id).offset(x: 12, y: 104) }
        }
        .animation(Motion.fade(reduceMotion), value: picking)
        .animation(Motion.fade(reduceMotion), value: pickingPair)
    }

    /// "10:30 – 10:55".
    nonisolated static func range(_ b: BoardFocusBlock) -> String {
        String(format: "%02d:%02d – %02d:%02d", b.startMinute / 60, b.startMinute % 60, b.endMinute / 60 % 24, b.endMinute % 60)
    }

    // MARK: - Focus on

    private func ticketRow(_ ticket: BoardTask?, board b: Board) -> some View {
        Button { picking.toggle(); pickingPair = false } label: {
            HStack(spacing: 7) {
                if let ticket {
                    NotchPriority(priority: ticket.effectivePriority)
                    if let key = b.displayId(of: ticket) {
                        Text(key).font(.system(size: 11, design: .monospaced)).foregroundStyle(NotchInk.tertiary)
                    }
                    Text(ticket.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
                } else {
                    Text("Nothing approved today · focus on anything").font(.system(size: 12)).foregroundStyle(NotchInk.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: ComposerChip<EmptyView>.chevron(open: picking)).font(.system(size: 8, weight: .bold))
                    .foregroundStyle(NotchInk.tertiary)
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(ticket == nil)
        .accessibilityLabel(ticket.map { "Focus on \($0.title)" } ?? "Nothing approved today")
    }

    private func picker(_ b: Board, today: String, chosen: UUID?) -> some View {
        let rows = FocusPick.tickets(board: b, today: today).prefix(6).map { t in
            PopoverListRow(id: t.id.uuidString, title: t.title,
                           detail: [b.displayId(of: t), FocusPick.isToday(t, today: today) ? "today" : nil].compactMap { $0 }.joined(separator: " · "))
        }
        return NotchPopoverSurface {
            PopoverList(title: "Focus on", titleDetail: "approved, most pressing first", rows: Array(rows),
                        chosen: chosen?.uuidString, width: 320) { id in
                session.chosenTicket = UUID(uuidString: id)
                picking = false
            }
        }
    }

    // MARK: - Meanwhile

    private func pairRow(_ pair: BoardTask, board b: Board, count: Int) -> some View {
        let blue = Color(hex: NotchInk.working)
        return HStack(spacing: 7) {
            Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: "#D97757"))
            Text("Meanwhile, \(FocusSession.shortName(pair.agent)) on").font(.system(size: 12)).foregroundStyle(NotchInk.primary)
                .lineLimit(1).fixedSize()
            Button { if count > 1 { pickingPair.toggle(); picking = false } } label: {
                Text([b.displayId(of: pair), pair.title].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
            }
            .buttonStyle(.plain)
            .help(count > 1 ? "Pick another ticket for the agent" : "")
            Text("· \(BoardLogic.stage(of: pair).name)").font(.system(size: 12)).foregroundStyle(NotchInk.tertiary).lineLimit(1)
                .layoutPriority(-1)
            Spacer(minLength: 0)
            FocusSwitch(isOn: session.pairOn, tint: blue) { session.pairOn.toggle() }
                .help("Start focus also starts this ticket's run, as Start does")
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(blue.opacity(session.pairOn ? 0.12 : 0.06), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(blue.opacity(session.pairOn ? 0.35 : 0), lineWidth: 1))
    }

    private func pairPicker(_ pairs: [BoardTask], board b: Board, chosen: UUID?) -> some View {
        let rows = pairs.prefix(6).map { t in
            PopoverListRow(id: t.id.uuidString, title: t.title, detail: b.displayId(of: t))
        }
        return NotchPopoverSurface {
            PopoverList(title: "Beside you", titleDetail: "an agent on another ticket", rows: Array(rows),
                        chosen: chosen?.uuidString, width: 320) { id in
                session.chosenPair = UUID(uuidString: id)
                pickingPair = false
            }
        }
    }
}

/// A small switch on black: 28 × 16, the knob sliding on `Motion.select`.
struct FocusSwitch: View {
    let isOn: Bool
    let tint: Color
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? tint : Color.white.opacity(0.18))
                Circle().fill(Color.white).frame(width: 12, height: 12).padding(2)
            }
            .frame(width: 28, height: 16)
            .animation(Motion.select(reduceMotion), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityLabel(isOn ? "On" : "Off")
    }
}
