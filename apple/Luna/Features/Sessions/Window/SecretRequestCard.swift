import SwiftUI
import LunaCore
import LunaDesign

/// The agent asks for a key (Labs: Session tools), as GxAutomation draws it:
/// the name, why, a secure field, Give to this session and Refuse. What is
/// typed lives in this view's state until Give hands it to the session's
/// Keychain item (`SessionAskDesk.give`); the agent hears only its name.
struct SecretRequestCard: View {
    let request: SessionAsks.SecretRequest
    let agent: String
    var desk: SessionAskDesk = .shared
    @State private var value = ""

    nonisolated static func title(agent: String, name: String) -> String { "\(agent) needs \(name)" }
    nonisolated static let note = "It goes into this session's environment, never into the conversation."

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.title(agent: agent, name: request.name)).font(.system(size: 13, weight: .semibold))
            Text(request.why.isEmpty ? Self.note : "\(request.why) \(Self.note)")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField(request.name, text: $value)
                .textFieldStyle(.plain).font(.system(size: 12))
                .padding(.horizontal, 9).frame(height: 30)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 7, style: .continuous))
                .onSubmit(give)
            HStack(spacing: 6) {
                Button("Give to this session", action: give).buttonStyle(InspectorButtonStyle(tone: .primary)).disabled(value.isEmpty)
                Button("Refuse") { desk.refuse(request.id) }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func give() {
        guard !value.isEmpty else { return }
        desk.give(request.id, value: value)
        value = ""
    }
}
