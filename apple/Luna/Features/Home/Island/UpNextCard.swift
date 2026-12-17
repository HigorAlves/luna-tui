import SwiftUI
import LunaDesign

/// Home's right card (NotchHome): up to three lines from the rest of the
/// day, each led by its time and ending in its one action — Join in calendar
/// blue, Approve and Start in the buddy's colour, ↗ for the window — on the
/// time-led row Today draws too (`NotchTimeRow`). After an absence its label
/// gives way to the Digest line, in the buddy's voice.
struct UpNextCard: View {
    var state: IslandState
    @Environment(SnapService.self) private var snap
    @Environment(PomodoroEngine.self) private var engine
    @Environment(RunController.self) private var runs
    @Environment(BoardNavigator.self) private var navigator
    let lines: [UpNextLine]
    /// What happened while you were away (`HomeDigest.line`).
    var digest: String? = nil
    /// The machine's: its links open it and mark it seen.
    var digestIsMachines = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let digest, digestIsMachines {
                InboxDigestStrip(line: InboxMachine.short(digest)).padding(.bottom, 2)
            } else if let digest {
                Text(digest)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(NotchInk.theme)
                    .lineLimit(1).truncationMode(.tail)
                    .help(digest)
                    .padding(.bottom, 2)
            } else {
                Text("UP NEXT")
                    .font(.system(size: 10, weight: .bold)).tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(.bottom, 2)
            }
            if lines.isEmpty {
                Text("Nothing else today.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchInk.tertiary)
                    .frame(height: NotchRowMetrics.height)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: HomeCard.fill), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private func row(_ line: UpNextLine) -> some View {
        NotchTimeRow(time: line.lead, timeWidth: 44, mark: line.rowMark, title: line.text, detail: line.detail) {
            HStack(spacing: 4) {
                if let a = line.action { button(a, line: line) }
                // "Not now": the desk stays where it is, and Up next stops offering it.
                if line.kind == .desk {
                    Button { snap.desks?.dismissOffer() } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(NotchInk.tertiary).frame(width: 14, height: 16).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Not now")
                }
            }
        }
        .contentShape(.rect)
        .onTapGesture { go(line.destination) }
    }

    /// The tone a line's action takes: blue for calendar, the buddy's for what is yours to say yes to.
    nonisolated static func tone(_ a: UpNextLine.Action) -> NotchRowButton.Tone {
        switch a {
        case .join: .calendar
        case .start: .theme
        case .openInCalendar, .startFocus, .resumeFocus, .go: .quiet
        }
    }

    private func button(_ a: UpNextLine.Action, line: UpNextLine) -> some View {
        NotchRowButton(a.title, tone: Self.tone(a)) {
            switch a {
            case .join(let e): CalendarService.join(e)
            case .openInCalendar(let e): CalendarService.openInCalendar(e)
            // Start is only ever this click.
            case .start(let id): start(id)
            case .startFocus: engine.startFocus()
            case .resumeFocus: engine.resume()
            case .go: go(line.destination)
            }
        }
        .help(Self.help(a))
    }

    /// Start, from the click. One that does not launch says why: the
    /// gate's question is the window's sheet, so the window opens on the
    /// ticket; a refusal or a wait shows on the line (`HomeView`).
    private func start(_ id: UUID) {
        // Pressed again after a refusal: asked afresh.
        if runs.lastError?.task == id { runs.clearError() }
        runs.start(id)
        if HomeNow.startOutcome(id, gateAsks: runs.gateQuestion?.task, error: nil, queued: []) == .asks {
            navigator.show(task: id)
        }
    }

    nonisolated static func help(_ a: UpNextLine.Action) -> String {
        if case .openInCalendar = a { return "Open in Calendar" }
        return ""
    }

    private func go(_ destination: UpNextLine.Destination) {
        switch destination {
        case .tab(let tab): state.open(tab)
        case .integration(let integration): state.openIntegration(integration)
        case .plan: state.setView(.plan)
        case .inbox: navigator.showInbox(tab: Inbox.upNextTab())
        case .board(let task):
            if let task { navigator.show(task: task) } else { navigator.showToday() }
        case .coach:
            state.writing.lastRecapShown = Date()
            state.setView(.coach)
        case .desk(let id):
            // The windows move now, and only now: the offer moved nothing.
            snap.desks?.startPutBack(id)
        case .restoreBeforeFocus:
            snap.desks?.startRestore()
        case .git(let url):
            navigator.showGit(.split(.reviewRequested), pick: url)
        case .gitReady(let url):
            navigator.showGit(.split(.readyToMerge), pick: url)
        }
    }
}

/// Home's two cards, the boards' #141418 at a 14-point radius.
enum HomeCard {
    static let fill = "#141418"
}
