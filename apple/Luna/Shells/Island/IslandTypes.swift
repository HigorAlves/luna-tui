import Foundation
import BuddyEngine

// MARK: - The island

/// How much of the island there is: only the notch, the closed island with
/// its two ears, or open.
enum IslandMode: String, CaseIterable {
    case hidden
    case compact
    case expanded
}

/// What an open island shows. Every case needs an `IslandConst.viewLayouts` entry.
enum IslandView: String, CaseIterable {
    /// Home, with sessions and without.
    case overview, empty
    /// A session's turn ended: its news. What a session asks of you, an
    /// approval or a question, is the Inbox's card (`inbox`).
    case error, finished
    /// Three slaps in a row.
    case confused
    /// A file dropped on the notch, step by step.
    case upload, uploading, choose, mail
    /// The chat: fresh (`prompt`), and with a conversation going
    /// (`conversation`, the session's height). One view, mounted once.
    case prompt, conversation
    /// A line said for a moment (`IslandState.noteMessage`).
    case note
    case settings
    /// The buddy's hello, at launch or after a long absence.
    case greeting
    // The tabs: Home is `overview`, Sessions `claude` (and one `session`),
    // Focus `pomodoro`, Chat `prompt`, Today `plan`, Inbox `inbox` (and
    // `inboxZero`, the beat after its last answer).
    case inbox, inboxZero, claude, session, pomodoro
    /// A session whose turn is done: what it did, and what's next.
    case sessionDone
    /// The island opened as a stage for a scene: black, no bot of its own —
    /// the scene draws the buddy in it.
    case scene
    /// The drop zones while a window is dragged to the notch.
    case snapping
    /// After a snap that leaves space: the other windows that could fill it.
    case snapFill
    /// The windows parked in the notch.
    case parked
    /// One integration's card, opened from Home's Up next.
    case integration
    /// Write with Luna in the notch: a polish, a take, the week's coach.
    case write, speak, coach
    /// Ask Luna: listening, thinking, asking, the plan's preview (`ask`);
    /// then the buddy's line, a refusal or a failure (`askDone`).
    case ask, askDone
    /// Quick capture: a line into the board's Intake (⌃⌥Q).
    case capture
    /// Today's plan: now and next from the board and the calendar, and the
    /// buddy's line about it. The Today tab; opened too by a nudge, Up next
    /// or the timebox rung.
    case plan
}

// MARK: - The buddy

// MARK: - A permission request

/// A Claude Code permission request, as the approval card shows it.
struct ApprovalInfo: Equatable, Sendable {
    /// Which request this is. A click carries it, so it can only answer the
    /// request that was on screen when the user clicked.
    var id = UUID()
    var sessionId, tool: String
    /// The command it would run, or for a tool with none, what it touches.
    var command: String
    /// When it was held: the Inbox takes them oldest first.
    var since = Date()
    /// The agent's own word for why (Bash's `description`, Codex's `reason`), shown under the command.
    var reason: String? = nil
    /// For Claude's `ExitPlanMode`: the plan's Markdown, waiting on you.
    var plan: String? = nil
    /// What it would change, for the window's card (Labs: Session tools): an edit's diff, a command whole.
    var preview: ApprovalPreview? = nil
}

// MARK: - A session

/// One Claude Code session, as the island lists it.
struct AgentTask: Identifiable, Equatable {
    /// `claude_<session id>`.
    var id: String
    /// The project, from the session's folder.
    var name: String
    /// Its hex colour (`IslandConst.colorForProject`).
    var color: String
    var state: BotState
    /// The step the ticker shows, in `steps`: what it has done, newest last.
    var stepIndex = 0
    var steps: [String]
    var source: AgentSource
    var emote: BotEmote? = nil
    /// The folder it runs in, as its last event said.
    var sessionCwd: String? = nil
    /// Bundle id of the terminal this session runs in, straight from the
    /// hook's `__CFBundleIdentifier`. Used to jump back to the right window
    /// instead of guessing at a list of known terminals.
    var terminalBundleId: String? = nil
    /// When this session last reported anything. Drives ordering and the
    /// stale sweep — a terminal killed with Ctrl-C never sends SessionEnd, so
    /// without this its pill would live forever.
    var lastActivity: Date = .distantPast
    /// Claude Code's own transcript for this session. The only place the
    /// conversation text exists — hooks carry tool names, never replies.
    var transcriptPath: String? = nil
    // Measured by Claude Code and pushed by the mod after each turn.
    var context: ContextUsage? = nil
    /// What this session has cost so far, as Claude Code counts it.
    var costUSD: Double? = nil
    var model: String? = nil
    /// `default`, `acceptEdits`, `plan`, `auto`, … from any hook event.
    var permissionMode: String? = nil
    /// The mod this session runs, as it says in every post. Nil for a mod
    /// from before 0.3.0, which does not say.
    var modVersion: String? = nil
    var lastTurnSeconds: Int? = nil
    /// When the turn running now began (UserPromptSubmit); nil between turns.
    var turnStartedAt: Date? = nil
    /// Where the latest turn's steps begin in `steps`.
    var turnStepStart: Int? = nil

    /// The latest turn's tool steps, oldest first.
    var turnSteps: [String] {
        guard let start = turnStepStart else { return [] }
        return Array(steps.dropFirst(min(start, steps.count)))
    }
    /// A message Claude sent to the notch with `mcp__luna__notify` this turn.
    var notice: String? = nil
    /// Claude Code through its mod, or Codex through its hooks (`CodexHooks`).
    var agentKind: AgentKind = .claudeCode
}

/// How full a session's context window is.
struct ContextUsage: Equatable, Sendable {
    var tokens: Int
    var window: Int
    var percent: Int
}

/// One of the account's rate-limit windows, as Claude Code reports it.
struct RateLimitWindow: Equatable, Sendable {
    var kind: String
    var percentUsed: Int
    var resetsAt: Date?

    /// "5h", "7d", or the raw kind for one Luna does not know yet.
    var label: String {
        switch kind {
        case "five_hour": "5h"
        case "seven_day": "7d"
        case "seven_day_opus": "7d Opus"
        case "seven_day_sonnet": "7d Sonnet"
        default: kind.replacingOccurrences(of: "_", with: " ")
        }
    }
}

extension AgentTask {
    /// `claude-opus-5-5` → "Opus 5.5". Unknown ids are shown as they are.
    static func displayModel(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "claude" else { return id }
        // A trailing date stamp is noise in a chip.
        let numbers = parts.dropFirst(2).filter { $0.count <= 2 && Int($0) != nil }
        guard !numbers.isEmpty else { return id }
        return parts[1].capitalized + " " + numbers.joined(separator: ".")
    }

    /// The session's permission mode as a word, or nil for the default one.
    static func displayMode(_ mode: String) -> String? {
        switch mode {
        case "default": nil
        case "acceptEdits": "Accept edits"
        case "bypassPermissions": "Bypass"
        case "dontAsk": "Don't ask"
        default: mode.prefix(1).uppercased() + mode.dropFirst()
        }
    }

    /// Whether a task id is a Claude Code session (`claude_<sessionId>`).
    static func isClaudeSession(_ id: String) -> Bool {
        id.hasPrefix("claude_")
    }
}

extension BotState {
    /// Mid-turn: Claude Code is doing something or waiting on the user.
    var isProcessing: Bool {
        switch self {
        case .working, .thinking, .searching, .approval, .question: return true
        default: return false
        }
    }
}

/// Where a row comes from.
enum AgentSource: Equatable {
    case claudeCode
    /// One of the polled services: Vercel, GitHub.
    case integration
}

// MARK: - Sizes

/// How tall an open view is, and where it puts the buddy if not on the rail.
struct ViewLayout {
    let height: CGFloat
    /// Where the buddy sits, for the few views that place it themselves.
    /// Nil puts it on the rail, like every tab.
    var bot: (x: CGFloat, y: CGFloat, diameter: CGFloat)? = nil
}

/// The island's measurements, in points.
enum IslandConst {
    /// A notch's size when the Mac cannot say (`IslandState.notchWidth`).
    static let notchWidth: CGFloat = 184, notchHeight: CGFloat = 32
    /// How wide the island opens: wide enough that the header's six tabs and
    /// its actions each have a side of the camera (`headerGap`), on a display
    /// with a camera or without one.
    static let expandedWidth: CGFloat = 780
    /// What the moments draw on (the greeting, the file drop, a scene's
    /// stage): their studies' 640 points, centred in the open island.
    static let momentWidth: CGFloat = 640
    static let momentInset: CGFloat = (expandedWidth - momentWidth) / 2

    /// The header's gap over the camera: the notch and 12 points either
    /// side, so nothing is ever drawn under it. A display with no camera
    /// has no gap, and the two halves of the header close up.
    static func headerGap(notchWidth: CGFloat, hasCamera: Bool) -> CGFloat {
        hasCamera ? notchWidth + 2 * 12 : 0
    }
    /// The closed island's two ears, either side of the notch: the buddy in
    /// the left one, the rung in the right, each 12 points in from the
    /// island's edge. Wide enough for one glyph and one number, "3/5 · 1:12"
    /// (docs/design/island/island-redesign.html, "Closed").
    static let earWidth: CGFloat = 118
    /// How far in from the closed island's edges the buddy and the rung sit.
    static let earInset: CGFloat = 12
    /// Its lower corners: closed, and open.
    static let roundedCorner: CGFloat = 14, expandedCorner: CGFloat = 22

    /// The header's height: what sits over every view, and what the buddy
    /// is centred under.
    static let headerHeight: CGFloat = 32

    /// The buddy's place on every tab, for an island `height` tall: at x 56,
    /// centred in the space under the header — 96 at glance, 140 at read,
    /// 176 for a session. It keeps its x, so it never moves sideways; its y
    /// moves with the shell, in the shell's transaction
    /// (docs/design/island/island-redesign.html, "The buddy's place").
    static func rail(height: CGFloat) -> CGPoint {
        CGPoint(x: 56, y: headerHeight + (height - headerHeight) / 2)
    }
    static let railDiameter: CGFloat = 48
    /// Where a view's content starts, clear of the rail.
    static let contentLeading: CGFloat = 106

    /// The two heights: what is glanced at, and what is read.
    static let glance: CGFloat = 160
    static let read: CGFloat = 248
    /// What is read like a terminal: one session, and a chat with a conversation going.
    static let session: CGFloat = 320

    static let viewLayouts: [IslandView: ViewLayout] = [
        .overview:  ViewLayout(height: glance),
        .empty:     ViewLayout(height: glance),
        .error:     ViewLayout(height: glance),
        .finished:  ViewLayout(height: glance),
        .confused:  ViewLayout(height: glance),
        .note:      ViewLayout(height: glance),
        .settings:  ViewLayout(height: glance),
        .capture:   ViewLayout(height: glance),
        // Today's plan: now, next, the rest of the day's tasks.
        .plan:      ViewLayout(height: read),
        .pomodoro:  ViewLayout(height: read),
        .integration: ViewLayout(height: glance),
        .snapFill:  ViewLayout(height: glance),
        .parked:    ViewLayout(height: glance),
        .askDone:   ViewLayout(height: glance),
        .claude:    ViewLayout(height: read),
        // What needs you, one at a time; then, after the last answer, what you did.
        .inbox:     ViewLayout(height: read),
        .inboxZero: ViewLayout(height: glance),
        .prompt:    ViewLayout(height: read),
        // A conversation going: the replies, their rows and the composer.
        .conversation: ViewLayout(height: session),
        .mail:      ViewLayout(height: read),
        .write:     ViewLayout(height: read),
        .speak:     ViewLayout(height: read),
        .coach:     ViewLayout(height: read),
        // Four choices, or a plan's lines and its buttons.
        .ask:       ViewLayout(height: read),
        // Eight layout cards in two rows.
        .snapping:  ViewLayout(height: read),
        // Read like a terminal.
        .session:   ViewLayout(height: session),
        // Four numbers, the last line and the next step.
        .sessionDone: ViewLayout(height: read),
        // The upload canvas's own height. While uploading, the buddy is a
        // dot riding the bar: botPosition moves it along x.
        // The drop's canvas draws the buddy itself, at its study's place:
        // these keep it there rather than centring it.
        .upload:    ViewLayout(height: 176, bot: (56, 96, railDiameter)),
        .uploading: ViewLayout(height: 176, bot: (momentInset + 46, 118, 20)),
        .choose:    ViewLayout(height: 176, bot: (56, 96, railDiameter)),
        // These draw the buddy themselves; no BotPlacement.
        .scene:     ViewLayout(height: 196, bot: (expandedWidth / 2, 90, 0)),
        .greeting:  ViewLayout(height: 150, bot: (expandedWidth / 2, 90, 0)),
    ]

    /// The colours a project can get: distinct on the island's black, and
    /// none of them a state colour's exact hue.
    static let projectPalette = ["#EC4899", "#FF5A4E", "#2EC4A0", "#F29B38", "#7C5CFF",
                                 "#38BDF8", "#14C37C", "#EAB308", "#60A5FA", "#E879F9"]

    /// A project's colour, the same on every launch: FNV-1a over its name.
    /// `String.hashValue` is seeded afresh each run, so it cannot be used.
    static func colorForProject(_ name: String) -> String {
        var hash: UInt32 = 0x811C_9DC5
        for byte in name.trimmingCharacters(in: .whitespaces).lowercased().utf8 {
            hash = (hash ^ UInt32(byte)) &* 0x0100_0193
        }
        return projectPalette[Int(hash % UInt32(projectPalette.count))]
    }
}
