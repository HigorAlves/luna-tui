import SwiftUI
import BuddyEngine
import LunaDesign

/// The moments the island opens on its own for: error, finished and confused
/// (docs/design/island/island-redesign.html, "Moments"). An approval or a question
/// opens the Inbox on its card (`InboxIslandView`).

// MARK: - Error

struct ErrorView: View {
    var state: IslandState

    private var task: AgentTask? { state.focusTask }

    var body: some View {
        ZStack {
            CardBackground(wash: .red)
            VStack(alignment: .leading, spacing: 6) {
                AgentWho(task: task, label: task?.lastTurnSeconds.map { "stopped after \(TurnDuration.text(seconds: $0))" }
                         ?? "hit an error")
                Text(ErrorTitle.from(steps: task?.steps ?? []))
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 7) {
                    Text("The turn stopped before it finished. The terminal has the details.")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(hex: BotState.error.hex))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if TerminalOpener.ownIsRunning(task) {
                        PrimaryButton("Open terminal") {
                            TerminalOpener.open(for: task)
                            NotificationCenter.closeIsland()
                        }
                    }
                    SecondaryButton("OK") {
                        NotificationCenter.closeIsland()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.leading, IslandConst.contentLeading - 10)
    }
}

// MARK: - Finished

struct FinishedView: View {
    var state: IslandState

    private var task: AgentTask? { state.focusTask }

    var body: some View {
        ZStack {
            CardBackground(wash: .green)
            VStack(alignment: .leading, spacing: 6) {
                // A message Claude sent on purpose reads as Claude speaking,
                // not as the turn ending.
                let notice = task?.notice
                AgentWho(task: task, label: notice != nil ? "says"
                         : task?.lastTurnSeconds.map { "finished in \(TurnDuration.text(seconds: $0))" } ?? "finished")
                Text(notice ?? task?.steps.last ?? "Session finished")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .help(notice ?? task?.steps.last ?? "")
                Spacer(minLength: 0)
                HStack(spacing: 7) {
                    PrimaryButton("Reply") {
                        if let id = task?.id { state.setFocus(id); state.openSessionId = id }
                        state.setView(.session)
                    }
                    #if !APPSTORE
                    SecondaryButton("Open terminal") {
                        TerminalOpener.open(for: task)
                        NotificationCenter.closeIsland()
                    }
                    #endif
                    SecondaryButton("OK") {
                        NotificationCenter.closeIsland()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.leading, IslandConst.contentLeading - 10)
    }
}

// MARK: - Confused

/// After three quick slaps the buddy is dizzy and the island says so, then
/// goes back to what it was showing (`BuddyController.onDizzy`).
struct ConfusedView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Whoa, that’s a lot of pokes.").font(.system(size: 15, weight: .semibold))
            Text("Seeing stars. Back to work in three seconds.")
                .font(.system(size: 13)).foregroundStyle(Color(hex: "#9398A1"))
        }
        // The dizzy buddy takes the left of the card.
        .padding(EdgeInsets(top: 0, leading: 128, bottom: 0, trailing: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { CardBackground(wash: .pink) }
    }
}

// MARK: - Upload (drop zone)
