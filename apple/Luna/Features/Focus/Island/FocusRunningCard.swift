import SwiftUI
import BuddyEngine
import LunaDesign

/// A focus running (docs/design/island/island-redesign.html, "Focus" · running):
/// the timer, YOU on your ticket, BESIDE YOU the paired run's phase and
/// live step, then Pause (space), Done early, Stop.
struct FocusRunningCard: View {
    var engine: PomodoroEngine
    var session: FocusSession
    var board: BoardStore

    var body: some View {
        let b = board.board
        let task = engine.taskId.flatMap { id in b.tasks.first { $0.id == id } }
        FocusCard {
            HStack(spacing: 14) {
                CountdownRing(progress: engine.progress, phase: engine.phase, display: engine.display,
                              isRunning: engine.isRunning, diameter: 76, lineWidth: 6, timeSize: 15, showsLabel: false)
                    .frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 4) {
                    let ink = NotchInk.text(NotchInk.focus)
                    if let task {
                        Text(["YOU", b.displayId(of: task)].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(ink)
                        Text(task.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
                        Text(FocusWords.progress(task, plus: engine.elapsed)).font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
                    } else {
                        Text(engine.isRunning ? "YOU · FOCUSING" : "YOU · PAUSED").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(ink)
                        Text(engine.phase == .stopwatch ? "Open-ended focus" : "Focus on anything")
                            .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(NotchInk.primary)
                        Text("\(FocusWords.length(seconds: engine.elapsed)) so far").font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
                    }
                }
                Spacer(minLength: 0)
            }
            if let id = session.pairedTicket, let pair = b.tasks.first(where: { $0.id == id }) {
                BesideYouRow(task: pair, key: b.displayId(of: pair))
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                NotchButton(engine.isRunning ? "Pause" : "Resume", key: "space") { engine.toggle() }
                if engine.phase == .focus { NotchButton("Done early") { engine.finishEarly() } }
                NotchButton("Stop", kind: .destructive) { engine.stop() }
                Spacer(minLength: 0)
            }
        }
    }
}

/// BESIDE YOU: the paired ticket, its phase and its live step. A view of its
/// own: the step comes from the session's messages, which change a beat at a
/// time while its agent streams, and only this row reads them.
struct BesideYouRow: View {
    let task: BoardTask
    let key: String?
    var runs: RunController = .shared

    /// "phase 3 of 5 · Edit HookServer.swift", "working", "waits for you".
    nonisolated static func line(phaseIndex: Int?, totalPhases: Int?, phase: String?, step: String?, state: RunState?) -> String {
        var parts: [String] = []
        if let i = phaseIndex, let n = totalPhases, n > 0 { parts.append("phase \(i) of \(n)") } else if let phase { parts.append(phase) }
        switch state {
        case .waitingOnYou?, .blocked?: parts.append("waits for you")
        case .done?: parts.append("done")
        case .failed?, .stopped?: parts.append("stopped")
        default: if let step { parts.append(step) }
        }
        return parts.isEmpty ? "starting" : parts.joined(separator: " · ")
    }

    var body: some View {
        let blue = Color(hex: NotchInk.working)
        let session = runs.liveSession(for: task)
        let run = task.runs.last
        let step = session?.messages.last(where: { $0.role == .tool })?.tool?.label
        HStack(spacing: 7) {
            Image(systemName: "circle.dashed").font(.system(size: 11, weight: .semibold)).foregroundStyle(blue)
            Text("BESIDE YOU").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NotchInk.text(NotchInk.working))
            Text(key ?? task.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
            Text(Self.line(phaseIndex: run?.phaseIndex, totalPhases: run?.totalPhases, phase: run?.phase, step: step, state: runs.state(of: task)))
                .font(.system(size: 12)).foregroundStyle(NotchInk.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(blue.opacity(0.1), in: .rect(cornerRadius: 9, style: .continuous))
    }
}

/// HELD UNTIL YOUR BREAK, with what LETS THROUGH (Settings → Focus's list).
struct FocusHeldCard: View {
    var session: FocusSession
    var rules: FocusRules

    var body: some View {
        // "Codex · 6 m" moves as the minute turns, on the engine's tick (`minuteNow`).
        let rows = FocusHeld.rows(session.heldNow(), now: session.engine.minuteNow)
        FocusCard {
            FocusLabel("HELD UNTIL YOUR BREAK")
            if rows.isEmpty {
                Text(rules.quiet ? "Nothing yet. Approvals, questions and messages wait here." : "Nothing yet. Messages wait here.")
                    .font(.system(size: 11)).foregroundStyle(NotchInk.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows, id: \.kind) { row in
                HStack(spacing: 6) {
                    if row.kind == .message {
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.6)).frame(width: 7, height: 7)
                    } else {
                        Circle().fill(Color(hex: row.kind == .question ? BotState.question.hex : NotchInk.needsYou)).frame(width: 7, height: 7)
                    }
                    Text(row.title).font(.system(size: 11.5)).foregroundStyle(NotchInk.primary)
                    Spacer(minLength: 0)
                    Text(row.detail).font(.system(size: 10.5)).foregroundStyle(NotchInk.tertiary).lineLimit(1)
                }
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            FocusLabel("LETS THROUGH")
            WrapLayout(spacing: 4) {
                ForEach(rules.tokens, id: \.self) { FocusToken($0) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The break running: its ring in the break's colour, the buddy's idea, Skip and Stop.
struct FocusBreakCard: View {
    var engine: PomodoroEngine

    var body: some View {
        let idea = BreakIdea.pick(engine.completedFocus)
        FocusCard {
            HStack(spacing: 14) {
                CountdownRing(progress: engine.progress, phase: engine.phase, display: engine.display,
                              isRunning: engine.isRunning, diameter: 76, lineWidth: 6, timeSize: 15, showsLabel: false)
                    .frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 4) {
                    Text(engine.phase == .longBreak ? "LONG BREAK" : "BREAK").font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(NotchInk.text(engine.phase.accentHex))
                    Text(idea.text).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
                    Text("The next focus starts when you say").font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                NotchButton(engine.isRunning ? "Pause" : "Resume", key: "space") { engine.toggle() }
                NotchButton("End break") { engine.skip() }
                NotchButton("Stop", kind: .destructive) { engine.stop() }
                Spacer(minLength: 0)
            }
        }
    }
}
