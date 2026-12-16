import SwiftUI
import BuddyEngine
import LunaDesign

/// The island's email composer, for the file just dropped. What is typed is
/// kept in `IslandDrafts`: this view is unmounted while another tab shows, and
/// a send can outlast it. `MailSender` sends, and only when Send is clicked.
struct MailView: View {
    var state: IslandState
    @Environment(IslandDrafts.self) private var drafts
    @Environment(\.playSound) private var playSound

    private var mail: MailDraft { drafts.mail }
    private var file: DroppedFile? { state.droppedFile }

    private static let quiet = Color(hex: IslandStyle.quietHex)
    private static let text = Color(hex: "#F3F7FC")
    private static let problem = Color(hex: BotState.error.hex)

    var body: some View {
        @Bindable var drafts = drafts
        return VStack(alignment: .leading, spacing: 6) {
            title
            MailField(label: "To", placeholder: "address@example.com", text: $drafts.mail.to)
            MailField(label: "Subject", placeholder: file?.name ?? "Subject", text: $drafts.mail.subject)
            // The message scrolls inside its two lines rather than growing the island.
            TextEditor(text: $drafts.mail.body)
                .font(.system(size: 12.5))
                .foregroundStyle(Self.text)
                .scrollContentBackground(.hidden)
                .frame(height: 44)
                .padding(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
                .background(.white.opacity(0.06), in: .rect(cornerRadius: 10))
            if !mail.status.isEmpty {
                Text(mail.status).font(.system(size: 11)).foregroundStyle(Self.problem)
            }
            HStack(spacing: 8) {
                PrimaryButton("Send", action: send)
                SecondaryButton("Cancel") { state.setView(.choose) }
            }
        }
        .padding(EdgeInsets(top: 8, leading: 92, bottom: 8, trailing: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { CardBackground(wash: nil) }
        .onAppear { drafts.beginMail(forFile: file?.name) }
    }

    /// "New email with report.pdf".
    private var title: some View {
        HStack(spacing: 6) {
            Text("New email").font(.system(size: 12, weight: .semibold))
            if let name = file?.name {
                Text("with").font(.system(size: 12)).foregroundStyle(Self.quiet)
                Text(name).font(.system(size: 12)).foregroundStyle(Self.quiet)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func send() {
        guard !mail.to.isEmpty else { drafts.mail.status = "Missing recipient."; return }
        let message = MailSender.Message(to: mail.to,
                                         subject: mail.subject.isEmpty ? (file?.name ?? "File") : mail.subject,
                                         body: mail.body, attachment: file?.url)
        if let problem = MailSender.handToMail(message) { drafts.mail.status = problem } else { sent(to: message.to) }
    }

    /// The buddy winks, the island says so for two seconds, then closes.
    private func sent(to recipient: String) {
        drafts.mailSent()
        playSound("send")
        state.buddy.emote(.wink)
        state.noteMessage = "Email sent to \(recipient)."
        state.setView(.note)
        Task {
            try? await Task.sleep(for: .seconds(2))
            NotificationCenter.closeIsland()
        }
    }
}

// MARK: - Prompt (chat)
