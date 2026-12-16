import SwiftUI
import LunaDesign

/// Find in a session (⌘F, Labs: Session tools), under the header: the words, "3 of 12", the
/// steps, Messages | Also tool output, Done. ↩ steps on, ⇧↩ back, esc closes.
struct ThreadFindBar: View {
    @Binding var query: String
    @Binding var scope: ThreadFind.Scope
    let current: Int?
    let count: Int
    let onStep: (_ forward: Bool) -> Void
    let onDone: () -> Void
    @FocusState private var focused: Bool

    static let scopes = [ThemedSegment(id: ThreadFind.Scope.messages, label: "Messages"),
                         ThemedSegment(id: ThreadFind.Scope.alsoTools, label: "Also tool output")]

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("Find in this session", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focused)
                    .onSubmit { onStep(true) }
                    .onExitCommand(perform: onDone)
                if !query.isEmpty {
                    Text(ThreadFind.counter(current: current, count: count))
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(width: 300, height: 26)
            .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(SettingsTheme.accent.opacity(0.5)))
            stepButton("chevron.up", "Previous match (⇧↩)") { onStep(false) }
            stepButton("chevron.down", "Next match (↩)") { onStep(true) }
            ThemedSegments(segments: Self.scopes, selection: $scope, labelPadding: 8, labelSize: 11).fixedSize()
            Spacer(minLength: 8)
            Text("Matches inside folded work open as you step")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
            Button(action: onDone) {
                HStack(spacing: 5) {
                    Text("Done")
                    Text("esc").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.12)))
                }
                .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 26).contentShape(.rect)
            }
            .buttonStyle(.plain)
            // ⇧↩ steps back while the field has the cursor.
            Button("Previous match") { onStep(false) }
                .keyboardShortcut(.return, modifiers: .shift)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(SettingsTheme.page)
        .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
        .onAppear { focused = true }
    }

    private func stepButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .help(help)
    }
}
