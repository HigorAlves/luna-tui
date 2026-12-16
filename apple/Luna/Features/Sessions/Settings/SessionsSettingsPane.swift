import SwiftUI
import LunaDesign
import AppKit

/// Settings → AI Tools → Sessions: how a session starts, what it keeps, and
/// the window it is shown in. Every value is a `SessionsSettings` key, read
/// where it applies; "Start on this Mac" holds the engine, the fallback, who pays and the recipes.
struct SessionsSettingsPane: View {
    @Bindable var state: IslandState
    var flash: (String) -> Void = { _ in }
    @AppStorage(ClaudeWarmPool.settingKey) private var warmSpares = true
    @AppStorage(SessionsSettings.warmLimitKey) private var warmLimit = 2
    @AppStorage(SessionsSettings.warmMinutesKey) private var warmMinutes = 10
    @AppStorage(SessionsSettings.rowsKey) private var rowsKept = 200
    @AppStorage(SessionsSettings.transcriptNamesKey) private var writeTranscriptNames = true
    @AppStorage(SessionsSettings.previousKeepKey) private var previousKeep = 30
    @AppStorage(SessionsSettings.closeEmptyKey) private var closeEmpty = false
    @AppStorage(Speakable.backgroundKey) private var readsInBackground = Speakable.backgroundDefault
    @Environment(AgentSessionStore.self) private var store
    @State private var confirmingClear = false

    /// What the App Store build says in place of the window's settings.
    nonisolated static let appStoreLine = "Sessions need Luna's direct build: the App Store build cannot start other programs, so it runs no Claude Code or Codex session and has no harness to choose."

    private static let sample = """
    **Fixed.** The poll interval only dropped to 10 Hz while the pointer was still; `pollInterval(for:pointerStill:)` now ignores synthetic moves.

    - `IdleCostTests`: 6 passed
    - No other suite touched
    """

    var body: some View {
        let type = AgentTypography(base: state.agentsFontSize)
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Chat text", symbol: "textformat.size")
            SettingsCard {
                SettingsRow(title: "Text size", symbol: "textformat",
                            subtitle: "The thread, the composer and the cards. Captions and code follow.") {
                    HStack(spacing: 10) {
                        Slider(value: $state.agentsFontSize, in: Double(AgentTypography.range.lowerBound)...Double(AgentTypography.range.upperBound), step: 1) {
                            Text("Text size")
                        } minimumValueLabel: {
                            Image(systemName: "textformat.size.smaller")
                        } maximumValueLabel: {
                            Image(systemName: "textformat.size.larger")
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        Text("\(Int(state.agentsFontSize)) pt").font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                        Button("Reset") { state.agentsFontSize = 14 }.controlSize(.small)
                            .disabled(state.agentsFontSize == 14)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sample").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    MarkdownView(text: Self.sample, baseSize: type.body, tint: .primary,
                                 lineSpacing: type.lineSpacing, codeFill: Color.primary.opacity(0.07))
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            SettingsFootnote(text: "Default 14 pt. The island keeps its own sizes.")

            #if APPSTORE
            SettingsSectionHeader(title: "The window", symbol: "sparkles.rectangle.stack").padding(.top, 10)
            SettingsFootnote(text: Self.appStoreLine)
            #else
            newSessions
            theWindow
            history
            if store.flags.isOn(.sessionsPro) { SnippetsSection(); SchedulesSection() }
            terminal
            related
            #endif
            SettingsSectionHeader(title: "Start on this Mac", symbol: "play.circle").padding(.top, 10)
            SettingsFootnote(text: Self.startLine)
            HarnessesPane(flash: flash)
        }
    }

    /// What "Start on this Mac" is.
    nonisolated static let startLine = "Runs the ticket in a Luna session on this Mac instead of the Harness's pipeline. The Harness keeps tracking it."

    #if !APPSTORE
    // MARK: - New sessions

    /// The engines whose defaults are set here, in the order the composer lists them.
    private static let engines: [AgentKind] = [.claudeCode, .codex, .apple]

    @ViewBuilder private var newSessions: some View {
        SettingsSectionHeader(title: "New sessions", symbol: "plus.bubble").padding(.top, 10)
        SettingsCard {
            ForEach(Self.engines, id: \.self) { kind in
                SettingsRow(title: "\(kind.displayName) · Permissions", symbol: "checkmark.shield",
                            subtitle: Self.modeDetail(kind)) {
                    DefaultMenu(key: SessionsSettings.modeKey(kind), fallback: AgentSession.defaultMode(kind),
                                options: SessionsSettings.defaultableModes(kind).map { ($0.id, $0.label) })
                }
                if kind.builtInModels.count > 1 {
                    SettingsRow(title: "\(kind.displayName) · Model", symbol: "cpu") {
                        DefaultMenu(key: SessionsSettings.modelKey(kind), fallback: "default",
                                    options: kind.builtInModels.map { ($0.id, $0.label) })
                    }
                }
                if AgentComposer.efforts(kind).count > 1 {
                    SettingsRow(title: "\(kind.displayName) · Effort", symbol: "gauge.with.dots.needle.50percent") {
                        DefaultMenu(key: SessionsSettings.effortKey(kind), fallback: "default",
                                    options: AgentComposer.efforts(kind).map { ($0.id, $0.label) })
                    }
                }
            }
        }
        SettingsFootnote(text: "What a session started from Luna's window begins with; the composer's chips still change it for that session. A ticket's Start keeps the stage's own mode. Full access is never a default: it is chosen for one session.")
    }

    private static func modeDetail(_ kind: AgentKind) -> String? {
        kind == .claudeCode ? "How much it may do before asking." : nil
    }

    // MARK: - The window

    @ViewBuilder private var theWindow: some View {
        SettingsSectionHeader(title: "The window", symbol: "sparkles.rectangle.stack").padding(.top, 10)
        SettingsCard {
            SettingsRow(title: "Luna's window", symbol: "macwindow",
                        subtitle: "The board, and the Claude Code and Codex sessions Luna runs on the sign-in you already have. ⌘⇧B from any app, or the menu bar.") {
                Button("Open") { AppDelegate.shared?.openAgents() }.controlSize(.small)
            }
        }
        SettingsFootnote(text: "Sessions run as Luna's own child processes on the CLIs' login; a ticket set to a · API choice hands that CLI your key (Start on this Mac, below). Direct build only; the App Store build cannot start other programs.")

        SettingsCard {
            SettingsRow(title: "Start the next turn early", symbol: "bolt.horizontal",
                        subtitle: "After a Claude Code turn, its next process starts and waits, so a follow-up answers sooner.") {
                Toggle("Start the next turn early", isOn: $warmSpares).labelsHidden().toggleStyle(.switch)
                    .tint(SettingsTheme.accent)
                    .onChange(of: warmSpares) { _, on in if !on { store.warmPool.dropAll() } }
            }
            if warmSpares {
                SettingsRow(title: "Sessions kept ready", symbol: "square.stack.3d.up",
                            subtitle: "One idle process each; the most recent sessions keep one.") {
                    SettingsStepper(label: "Sessions kept ready", value: "\(warmLimit)",
                                    canDecrement: warmLimit > SessionsSettings.warmLimits.lowerBound,
                                    canIncrement: warmLimit < SessionsSettings.warmLimits.upperBound, width: 80,
                                    decrement: { setWarmLimit(warmLimit - 1) }, increment: { setWarmLimit(warmLimit + 1) })
                }
                SettingsRow(title: "Keep each for", symbol: "timer") {
                    Picker("Keep each for", selection: $warmMinutes) {
                        ForEach(SessionsSettings.warmMinuteChoices, id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
        SettingsFootnote(text: "Two for ten minutes unless you say otherwise. A spare that waits longer is ended and the turn starts cold.")
    }

    private func setWarmLimit(_ n: Int) {
        warmLimit = min(max(n, SessionsSettings.warmLimits.lowerBound), SessionsSettings.warmLimits.upperBound)
        // Fewer allowed than kept: the extras go now, not at the next turn.
        if warmLimit < store.warmPool.count { store.warmPool.dropAll() }
    }

    // MARK: - History and names

    /// Close keeps sessions in Previous (Labs: Session tools).
    private var keepsClosed: Bool { store.flags.isOn(.sessionsPro) }
    private var clearWords: (title: String, button: String, message: String) {
        PreviousSessions.clearWords(count: store.clearable.count, keeps: keepsClosed)
    }

    @ViewBuilder private var history: some View {
        SettingsSectionHeader(title: "History and names", symbol: "clock.arrow.circlepath").padding(.top, 10)
        SettingsCard {
            SettingsRow(title: "Rows kept per session", symbol: "text.line.last.and.arrowtriangle.forward",
                        subtitle: "Older rows leave the window's thread, not the CLI's own transcript.") {
                Picker("Rows kept per session", selection: $rowsKept) {
                    ForEach(SessionsSettings.rowChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if keepsClosed {
                SettingsRow(title: "Keep closed sessions", symbol: "clock.arrow.circlepath",
                            subtitle: "Close moves a session to Previous sessions, with Restore. Older ones go when Luna starts.") {
                    Picker("Keep closed sessions", selection: $previousKeep) {
                        ForEach(SessionsSettings.previousKeepChoices, id: \.self) {
                            Text(PreviousSessions.keepLabel($0 == 0 ? nil : $0)).tag($0)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingsToggleRow(title: "Close empty sessions", symbol: "rectangle.stack.badge.minus",
                                  subtitle: "A new session in a folder moves that folder's sessions with no messages to Previous.",
                                  isOn: $closeEmpty)
            }
            SettingsRow(title: "Clear session history", symbol: "trash",
                        subtitle: keepsClosed
                            ? "Moves the sessions that are idle to Previous sessions. Claude Code's and Codex's own transcripts are never touched."
                            : "Removes the sessions that are idle from Luna's window. Claude Code's and Codex's own transcripts are never touched.") {
                Button("Clear…") { confirmingClear = true }.controlSize(.small)
                    .disabled(store.clearable.isEmpty)
            }
            SettingsToggleRow(title: "Write my renames to Claude Code", symbol: "pencil.line",
                              subtitle: "A session you rename in Luna gets the line /rename writes in its transcript, so claude --resume shows the name. Off, the name stays in Luna.",
                              isOn: $writeTranscriptNames)
        }
        .confirmationDialog(clearWords.title, isPresented: $confirmingClear) {
            Button(clearWords.button, role: .destructive) { store.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(clearWords.message)
        }
        SettingsFootnote(text: "Two hundred rows unless you say otherwise.")
    }

    // MARK: - Terminal

    /// The known terminals this Mac has, by bundle ID, with the name Finder shows.
    private static func installedTerminals() -> [(id: String, name: String)] {
        TerminalOpener.known.compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
                (id, FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: ""))
            }
        }
    }

    @ViewBuilder private var terminal: some View {
        SettingsSectionHeader(title: "Terminal", symbol: "terminal").padding(.top, 10)
        SettingsCard {
            SettingsRow(title: "Open terminal raises", symbol: "macwindow.on.rectangle",
                        subtitle: "When the session's own terminal is not running.") {
                DefaultMenu(key: SessionsSettings.terminalKey, fallback: "automatic",
                            options: [("automatic", "Whichever is running")] + Self.installedTerminals().map { ($0.id, $0.name) })
            }
        }
        SettingsFootnote(text: "A session's own terminal always comes first. Automatic tries Ghostty, iTerm, Terminal, kitty, WezTerm, Alacritty, then VS Code.")
        if store.flags.isOn(.sessionsPro) {
            SettingsCard {
                SettingsRow(title: "Open files in", symbol: "chevron.left.forwardslash.chevron.right",
                            subtitle: "Where a reply's file:line opens, at its line.") {
                    DefaultMenu(key: ReplyLinksLive.editorKey, fallback: ReplyLinks.Editor.automatic.rawValue,
                                options: ReplyLinks.Editor.allCases.map { ($0.rawValue, $0.name) })
                }
            }
            .padding(.top, 6)
            SettingsCard {
                SettingsToggleRow(title: "Read replies in the background", symbol: "speaker.wave.2",
                                  subtitle: "A reply that lands while Luna isn't in front is read aloud on the Mac's voices.",
                                  isOn: $readsInBackground)
            }
            .padding(.top, 6)
        }
    }

    // MARK: - Related

    @ViewBuilder private var related: some View {
        SettingsSectionHeader(title: "Set elsewhere", symbol: "arrow.turn.down.right").padding(.top, 10)
        SettingsCard {
            link("Close the island after", "rectangle.compress.vertical", "How long the notch waits before it closes itself.", .general)
            link("Terminal beside the editor", "rectangle.split.2x1", "Where Open terminal puts the terminal next to your editor.", .snapping)
        }
    }

    private func link(_ title: String, _ symbol: String, _ subtitle: String, _ pane: SettingsPane) -> some View {
        SettingsRow(title: title, symbol: symbol, subtitle: subtitle) {
            Button("Open") { state.openSettings(at: pane) }.controlSize(.small)
        }
    }
    #endif
}

#if !APPSTORE
/// A menu bound to one `SessionsSettings` key. A saved value the menu no
/// longer offers (a mode an engine dropped) is put back to the fallback.
private struct DefaultMenu: View {
    @AppStorage private var value: String
    let fallback: String
    let options: [(id: String, label: String)]

    init(key: String, fallback: String, options: [(id: String, label: String)]) {
        _value = AppStorage(wrappedValue: fallback, key)
        self.fallback = fallback
        self.options = options.map { (id: $0.0, label: $0.1) }
    }

    var body: some View {
        Picker("", selection: $value) {
            ForEach(options, id: \.id) { Text($0.label).tag($0.id) }
        }
        .labelsHidden().fixedSize()
        .onAppear { if !options.contains(where: { $0.id == value }) { value = fallback } }
    }
}
#endif
