import SwiftUI
import LunaDesign
import BuddyEngine

// MARK: - Island header (tabs + actions)

/// The six tabs left of the camera; what needs you, Drop and Settings right
/// of it: each half of the header has its own side, and nothing is drawn
/// under the camera (`IslandConst.headerGap`). With no camera the gap closes.
/// The tab you are on shows its icon and name in the buddy's theme; a dot on
/// another tab says something there wants you, in the colour of what it is
/// (docs/design/island/island-redesign.html, "Header").
struct IslandHeader: View {
    var state: IslandState
    @Environment(PomodoroEngine.self) private var engine
    @Environment(InboxSay.self) private var inboxSay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The current tab's colour. Read in the body, so a new buddy redraws.
    static func accentHex(_ state: IslandState) -> String { state.theme.island }

    var body: some View {
        // Today's dot moves with the clock, not with any state.
        TimelineView(.periodic(from: .now, by: 30)) { timeline in bar(now: timeline.date) }
    }

    /// What the dots read, worked out once a draw: asked per tab, the sessions
    /// were searched and the calendar filtered and sorted six times over.
    static func dotInputs(_ state: IslandState, needsYou: NeedsYou, now: Date, inboxSay: InboxSay = .shared) -> IslandTab.DotInputs {
        IslandTab.DotInputs(
            needsYou: needsYou.count,
            sessionWaits: needsYou.blocksAnAgent,
            sessionWorks: state.tasks.contains { [.working, .thinking, .searching].contains($0.state) },
            minutesToNextEvent: CalendarService.comingUp(state.calendarEvents, now: now).first
                .map { max(0, $0.startDate.timeIntervalSince(now) / 60) },
            githubNews: state.githubAnnouncement != nil || inboxSay.line != nil)
    }

    private func bar(now: Date) -> some View {
        let accent = Color(hex: Self.accentHex(state))
        let needs = state.needsYou()
        let dots = Self.dotInputs(state, needsYou: needs, now: now, inboxSay: inboxSay)
        let gap = IslandConst.headerGap(notchWidth: state.notchWidth, hasCamera: state.hasCamera)
        let side = (IslandConst.expandedWidth - gap) / 2
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(IslandTab.allCases, id: \.self) { tab in
                    if tab == .focus {
                        FocusHeaderTab(isOn: IslandTab.of(state.view) == tab, accent: accent, dot: tab.dot(dots)) { state.open(tab) }
                    } else {
                        // The Inbox names how many wait while it is chosen: "Inbox 4".
                        NotchTab(symbol: tab.symbol, label: tab.label, isOn: IslandTab.of(state.view) == tab,
                                 accent: accent, dot: tab.dot(dots),
                                 count: tab == .inbox && needs.count > 0 ? needs.count : nil) { state.open(tab) }
                    }
                }
            }
            .padding(.leading, 12)
            .frame(width: side, alignment: .leading)

            Spacer(minLength: gap)

            HStack(spacing: 4) {
                NewChatSlot(state: state)
                FocusHeaderNote()
                if let words = needs.headerText {
                    NeedsYouCount(text: words, lit: needs.lit(focusing: engine.isRunning)) {
                        state.open(.inbox)
                    }
                    .padding(.trailing, 4)
                }
                NotchTab(symbol: "tray.and.arrow.down", label: "Drop",
                         isOn: [.upload, .uploading, .choose].contains(state.view), accent: accent) {
                    state.setView(.upload)
                }
                NotchTab(symbol: "gearshape", label: "Settings", isOn: state.view == .settings, accent: accent) {
                    state.setView(.settings)
                }
            }
            .padding(.trailing, 12)
            .frame(width: side, alignment: .trailing)
        }
        .frame(width: IslandConst.expandedWidth)
        .frame(maxHeight: .infinity)
        .animation(Motion.select(reduceMotion), value: state.view)
    }
}

/// A conversation going: New chat, as ⌘N does it. Its own view, so the
/// chat's history is read here and not by the header, which every beat of a
/// streamed reply would otherwise draw again.
struct NewChatSlot: View {
    var state: IslandState

    var body: some View {
        if state.view == .conversation, !state.chatHistory.isEmpty {
            NewChatButton { state.newChat() }
                .disabled(state.chatWaiting)
                .padding(.trailing, 4)
        }
    }
}

/// The header's "New chat ⌘N", while the chat has a conversation going.
struct NewChatButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("New chat")
                Text("⌘N").opacity(0.7)
            }
            .font(.system(size: 11))
            .foregroundStyle(hovered ? NotchInk.primary : NotchInk.tertiary)
            .frame(height: 24)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Start the chat over")
    }
}

/// The header's "3 need you": an amber dot and the count, red when a P0
/// message, a red check or a clock gone over lights it. A click opens the Inbox.
struct NeedsYouCount: View {
    let text: String
    var lit = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(Color(hex: lit ? NotchInk.alarm : NotchInk.needsYou)).frame(width: 6, height: 6)
                Text(text).font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(hovered ? NotchInk.primary : NotchInk.secondary)
            }
            .frame(height: 24)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Open the Inbox")
    }
}

extension IslandState {
    /// Opens a tab, refreshing what it shows first.
    func open(_ tab: IslandTab, usage: UsageTracker = .shared, calendar: CalendarService = .shared) {
        // The user's click: the keyboard stays with the island across it (`KeyHandback`).
        IslandTabClick.note()
        switch tab {
        // The window in front is named as the chat comes into view, however
        // it was opened (`ChatDeck.islandShows`).
        case .chat: break
        case .sessions: usage.scanNow()
        // Re-read on open: permission may have been granted in System Settings
        // while the island was closed.
        case .today: calendar.refresh()
        // The pull requests that need you are the machine's: it is asked to read again.
        case .inbox:
            #if !APPSTORE
            Task { await MachineConnection.shared.github.refresh() }
            #endif
        case .home, .focus: break
        }
        setView(tab.view)
    }

    /// Names `front`, the app in front, as the chat's context — its window's
    /// name for the chip, its text only when a message says "this", so the
    /// chip can say "read if you say this" and mean it. The app's name and
    /// the target go on at once, so "this" reads that app even before the
    /// title is in; the title and the window's frame follow from `capture`,
    /// which asks the app through Accessibility and AppleScript and takes as
    /// long as it does to answer (waited for here, it held the main thread
    /// through the tab's own transition). A chat holding a context — what
    /// was read, a file, a window the buddy was dropped on — keeps it, and so
    /// does one that changed while the app answered.
    @discardableResult
    func attachContext(_ front: WindowContextCapture.Target?,
                       capture: @escaping (WindowContextCapture.Target) async -> (context: PromptContext, frame: CGRect?)?)
    -> Task<Void, Never>? {
        guard promptContext == nil, let front else { return nil }
        let named = PromptContext.window(appName: front.name, title: "", url: nil)
        promptContext = named
        promptTarget = PromptTarget(app: front)
        windowTextNote = nil
        return Task {
            guard let (context, frame) = await capture(front), promptContext == named else { return }
            promptContext = context
            promptTarget = PromptTarget(app: front, frame: frame)
        }
    }

    /// Opens an integration's card in the island.
    func openIntegration(_ integration: Integration) {
        openedIntegration = integration
        setView(.integration)
    }

    /// Opens the Settings window on a pane.
    func openSettings(at pane: SettingsPane) {
        requestedSettingsPane = pane
        NotificationCenter.default.post(Notification(name: .openFullSettings))
    }
}
