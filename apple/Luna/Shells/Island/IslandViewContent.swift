import SwiftUI
import LunaDesign
import BuddyEngine

// MARK: - Which view shows

struct IslandViewContent: View {
    let view: IslandView
    var state: IslandState
    @Environment(InboxDeck.self) private var deck
    @Environment(PomodoroEngine.self) private var engine
    @Environment(SnapService.self) private var snap
    @Environment(WritingService.self) private var writing
    @Environment(SpeakController.self) private var speak
    @Environment(AskController.self) private var ask
    @Environment(WritingCoach.self) private var coach: WritingCoach?

    var body: some View {
        switch view {
        case .overview, .empty: HomeView(state: state)
        case .error:     ErrorView(state: state)
        case .finished:  FinishedView(state: state)
        case .confused:  ConfusedView()
        case .upload:    UploadView(state: state)
        case .uploading: UploadingView(state: state)
        case .choose:    ChooseView(state: state)
        case .mail:      MailView(state: state)
        case .prompt, .conversation: PromptView(state: state)
        case .note:      NoteView(state: state)
        case .settings:  SettingsIslandView(state: state)
        case .plan:      TodayIslandView(state: state)
        case .capture:   CaptureIslandView(state: state)
        case .inbox:     InboxIslandView(state: state, deck: deck)
        case .inboxZero: InboxZeroView(state: state, deck: deck)
        case .claude:    SessionsTabView(state: state)
        case .session:   SessionDetailView(state: state)
        case .sessionDone: SessionDoneView(state: state)
        case .pomodoro:  PomodoroView(state: state, engine: engine)
        // Snapping lights in the buddy's colour, read here so a new buddy relights it.
        case .snapping:  SnapIslandView(palette: snap.palette,
                                        accent: .of(state),
                                        failure: snap.lastFailure,
                                        onGrant: { snap.grantPermission() },
                                        onClose: { snap.closePalette() })
        case .snapFill:
            if let fill = snap.fill { SnapFillView(fill: fill, accent: .of(state)) }
        case .parked:
            if let shelf = snap.shelf { ParkedView(shelf: shelf) }
        case .integration: IntegrationDetailView(state: state)
        case .write:     WriteIslandView(service: writing)
        case .speak:     SpeakIslandView(speak: speak)
        case .coach:     CoachIslandView(coach: coach ?? WritingCoach(context: LunaStore.shared.mainContext))
        // Ask lights in the buddy's colour, read here so a new buddy relights it.
        case .ask:       AskIslandView(ask: ask, accent: .of(state), theme: state.theme,
                                       buddyName: state.buddySettings.buddy.displayName)
        case .askDone:   AskDoneView(ask: ask, accent: .of(state), theme: state.theme,
                                     buddyName: state.buddySettings.buddy.displayName)
        case .greeting:  EmptyView()  // the greeting draws over the island itself
        case .scene:     EmptyView()  // the scene overlay draws the buddy here
        }
    }
}
