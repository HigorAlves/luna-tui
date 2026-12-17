import SwiftUI
import LunaDesign
import BuddyEngine

/// A side question beside the thread (Labs: Session tools, the Ghostex
/// study's pin 21): what was asked, the fork's answer as it comes, Bring back
/// and Discard. The fork itself never shows in the sidebar; what it asks of
/// you is answered here, through the same calls as every card.
struct SideQuestionPanel: View {
    var hookServer: HookServer = .shared
    let side: AgentSession
    let onBringBack: (String) -> Void
    let onDiscard: () -> Void

    var body: some View {
        let answer = SideQuestion.answer(side.messages)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left").foregroundStyle(SettingsTheme.accent)
                Text("Side question").font(.system(size: 12.5, weight: .semibold))
                Text("read only · \(side.kind.displayName)").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }
            if let asked = side.messages.last(where: { $0.role == .user })?.text {
                Text(asked).font(.system(size: 12))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(SettingsTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let answer {
                ScrollView {
                    MarkdownView(text: answer, baseSize: AgentTypography.current.small, tint: .primary,
                                 lineSpacing: AgentTypography.current.lineSpacing, codeFill: Color.primary.opacity(0.05),
                                 streaming: side.streaming)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            } else if case .failed(let why) = side.status {
                Label(why, systemImage: "exclamationmark.triangle").font(.system(size: 11.5))
                    .foregroundStyle(Color(hex: BotState.error.hex))
            } else {
                Text("\(side.kind.displayName) is reading…").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            asks
            HStack(spacing: 6) {
                Button("Bring back") { if let answer { onBringBack(answer) } }
                    .buttonStyle(.borderedProminent).tint(SettingsTheme.accent).disabled(answer == nil)
                    .help("The answer into the composer, as a quote")
                Button("Discard", action: onDiscard)
                    .help("Close the side question and delete it")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.1), radius: 12, y: 6)
    }

    /// What the fork waits on: the same cards, the same calls.
    @ViewBuilder private var asks: some View {
        let held = hookServer.held
        switch AgentCards.pending(for: side, approvals: held.approvals, questions: held.questions) {
        case .claudeApproval(let a):
            ApprovalCard(kind: a.tool == "Bash" ? .command : .fileChange, detail: a.command, reason: nil, preview: a.preview) { d in
                hookServer.decide(d, for: a.id)
            }
        case .claudeQuestion(let q):
            QuestionCard(question: q, onAnswer: { hookServer.answerQuestion($0, for: q.id) })
        case .none:
            EmptyView()
        }
    }
}
