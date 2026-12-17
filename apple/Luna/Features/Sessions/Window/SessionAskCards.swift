import SwiftUI
import LunaDesign
import BuddyEngine

/// What the agent asks of you, in its thread (Labs: Session tools), as
/// GxAutomation draws it: a limit and the send armed after it, the session
/// gone quiet, each step only you can do (`needs_you`), with
/// Done and Not now, and each key it asks for (`secret_request`). The same
/// steps are in Needs you and the notch's Inbox; a click here is the one
/// `SessionAskDesk.resolve`, as the Inbox's is. A key is asked here only.
struct SessionAskCards: View {
    let session: AgentSession
    var desk: SessionAskDesk = .shared

    var store: AgentSessionStore = .shared

    var body: some View {
        if session.limited || session.armed != nil { LimitCard(session: session, store: store) }
        if let quiet = store.quiet[session.id] { StallCard(session: session, quiet: quiet, store: store) }
        ForEach(desk.steps(for: session.id)) { step in
            StepCard(step: step, asker: session.title) { desk.resolve(step.id, $0) }
        }
        ForEach(desk.secrets(for: session.id)) { request in
            SecretRequestCard(request: request, agent: session.kind.displayName, desk: desk)
        }
    }
}

/// One step only you can do: who asks, the step, why, Done and Not now.
struct StepCard: View {
    let step: SessionAsks.Step
    let asker: String
    let onAnswer: (SessionAsks.Outcome) -> Void

    nonisolated static func head(_ asker: String) -> String { "\(asker) asks you" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.head(asker)).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(step.title).font(.system(size: 13, weight: .semibold))
            if !step.why.isEmpty {
                Text(step.why).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button("Done") { onAnswer(.done) }.buttonStyle(InspectorButtonStyle(tone: .primary))
                Button("Not now") { onAnswer(.notNow) }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: BotState.approval.hex).opacity(0.5)))
    }
}

/// Carry on after a limit (GxAutomation pin 42): the limit and its reset;
/// Continue at the reset arms one send (`ArmedSend`), Switch forks the
/// conversation to the other CLI (the fork's handoff). Armed, the line says
/// when it goes, with Cancel.
struct LimitCard: View {
    @Environment(BoardNavigator.self) private var navigator
    let session: AgentSession
    var store: AgentSessionStore = .shared

    /// The other CLI a limited session can carry on with.
    nonisolated static func other(_ kind: AgentKind) -> AgentKind? {
        switch kind {
        case .claudeCode: .codex
        case .codex: .claudeCode
        case .apple, .opencode: nil
        }
    }

    nonisolated static func title(_ kind: AgentKind, until: Date?) -> String {
        "\(kind.displayName)'s usage limit" + (until.map { " until \(ArmedSend.clock($0))" } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if session.limited {
                Text(Self.title(session.kind, until: session.limitedUntil)).font(.system(size: 13, weight: .semibold))
                Text("The turn stopped mid-way.").font(.system(size: 12)).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if let until = session.limitedUntil, session.armed == nil {
                        Button("Continue at \(ArmedSend.clock(until.addingTimeInterval(60)))") {
                            store.arm(.continueAfterLimit(until: until), for: session.id)
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .primary))
                    }
                    if let other = Self.other(session.kind) {
                        Button("Switch to \(other.displayName) now") {
                            if let fork = store.fork(session.id, on: other) { navigator.show(session: fork.uuidString) }
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .grey))
                    }
                }
                .padding(.top, 2)
            }
            if let armed = session.armed {
                HStack(spacing: 6) {
                    Image(systemName: "clock").font(.system(size: 11))
                    Text(ArmedSend.line(armed)).font(.system(size: 11.5))
                    Button("Cancel") { store.disarm(session.id) }
                        .buttonStyle(InspectorButtonStyle(tone: .plain, ink: SettingsTheme.accent))
                }
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}
