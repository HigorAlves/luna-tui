import Foundation
import BuddyEngine

// MARK: - Phase

/// The four things the timer can be doing.
///
/// `stopwatch` is deliberately part of the same enum rather than a parallel
/// mode flag: it shares the engine, the records and the chart, and differs only
/// in having no deadline and no successor.
enum PomodoroPhase: String, Codable, CaseIterable, Sendable {
    case focus
    case shortBreak
    case longBreak
    case stopwatch

    /// Whether time spent in this phase counts as focused work — it feeds the
    /// streak and the 7-day chart. A stopwatch run counts; a break does not.
    var isFocus: Bool {
        switch self {
        case .focus, .stopwatch: return true
        case .shortBreak, .longBreak: return false
        }
    }

    var label: String {
        switch self {
        case .focus:      return "FOCUS"
        case .shortBreak: return "SHORT BREAK"
        case .longBreak:  return "LONG BREAK"
        case .stopwatch:  return "STOPWATCH"
        }
    }

    /// Hex accent for the ring and the island wash.
    var accentHex: String {
        switch self {
        case .focus:      return BotState.error.hex   // the island's red — work
        case .shortBreak: return BotState.finished.hex   // green — rest
        case .longBreak:  return "#38BDF8"   // blue — the long rest
        case .stopwatch:  return BotState.thinking.hex   // violet — open-ended
        }
    }

    /// What follows this phase once it completes.
    ///
    /// The long break lands after every Nth *focus* session, which is why this
    /// takes the focus count rather than a phase count — chaining on total
    /// phases would put the long break in the wrong place as soon as a session
    /// is skipped.
    static func next(after phase: PomodoroPhase,
                     completedFocus: Int,
                     config: PomodoroConfig) -> PomodoroPhase {
        switch phase {
        case .stopwatch:
            // Open-ended by definition: it has no successor to chain into.
            return .stopwatch
        case .shortBreak, .longBreak:
            return .focus
        case .focus:
            let n = max(1, config.sessionsBeforeLongBreak)
            return completedFocus % n == 0 ? .longBreak : .shortBreak
        }
    }
}

// MARK: - Config

/// The user-tunable shape of a cycle. Persisted through `IslandState`'s
/// UserDefaults round-trip like every other setting.
struct PomodoroConfig: Codable, Equatable, Sendable {
    var focusMinutes: Double = 25
    var shortBreakMinutes: Double = 5
    var longBreakMinutes: Double = 15
    var sessionsBeforeLongBreak: Int = 4
    /// Chain straight into the next phase instead of waiting for a press.
    /// Off, and no longer a setting: the break starts on the user's ↩ and the
    /// next focus never starts by itself (docs/design/island/island-redesign.html,
    /// "Focus" · the end). The engine still honours it for its own tests.
    var autoChain: Bool = false
    /// Minutes of focus a day the week's dashed line and Plan my day aim for; 0 is none.
    var dailyGoalMinutes: Int = 120

    init(focusMinutes: Double = 25,
         shortBreakMinutes: Double = 5,
         longBreakMinutes: Double = 15,
         sessionsBeforeLongBreak: Int = 4,
         autoChain: Bool = false,
         dailyGoalMinutes: Int = 120) {
        self.focusMinutes = focusMinutes
        self.shortBreakMinutes = shortBreakMinutes
        self.longBreakMinutes = longBreakMinutes
        self.sessionsBeforeLongBreak = sessionsBeforeLongBreak
        self.autoChain = autoChain
        self.dailyGoalMinutes = dailyGoalMinutes
    }

    private enum CodingKeys: String, CodingKey {
        case focusMinutes, shortBreakMinutes, longBreakMinutes, sessionsBeforeLongBreak, autoChain, dailyGoalMinutes
    }

    /// Each field read on its own, with its default when missing: a value
    /// saved before the daily goal keeps its lengths. A saved `autoChain` is
    /// not read: the next phase waits for the user now, whatever was chosen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PomodoroConfig()
        focusMinutes = (try? c.decodeIfPresent(Double.self, forKey: .focusMinutes)) ?? d.focusMinutes
        shortBreakMinutes = (try? c.decodeIfPresent(Double.self, forKey: .shortBreakMinutes)) ?? d.shortBreakMinutes
        longBreakMinutes = (try? c.decodeIfPresent(Double.self, forKey: .longBreakMinutes)) ?? d.longBreakMinutes
        sessionsBeforeLongBreak = (try? c.decodeIfPresent(Int.self, forKey: .sessionsBeforeLongBreak)) ?? d.sessionsBeforeLongBreak
        autoChain = false
        dailyGoalMinutes = (try? c.decodeIfPresent(Int.self, forKey: .dailyGoalMinutes)) ?? d.dailyGoalMinutes
    }

    /// Seconds this phase should run for, or nil when it has no deadline.
    func duration(of phase: PomodoroPhase) -> TimeInterval? {
        switch phase {
        case .focus:      return max(1, focusMinutes) * 60
        case .shortBreak: return max(1, shortBreakMinutes) * 60
        case .longBreak:  return max(1, longBreakMinutes) * 60
        case .stopwatch:  return nil
        }
    }
}
