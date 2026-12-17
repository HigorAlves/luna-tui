import SwiftUI
import LunaDesign

// The pieces Settings → Chat's panes share (Slack's, Teams').

/// A row of a chat tool's pane: the label (and a hint under it) at the study's
/// width, then whatever it sets.
struct ChatSettingsRow<Content: View>: View {
    static var labelWidth: CGFloat { 128 }
    let title: String
    var hint: String? = nil
    var top = false
    @ViewBuilder var content: Content

    init(_ title: String, hint: String? = nil, top: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hint = hint
        self.top = top
        self.content = content()
    }

    var body: some View {
        HStack(alignment: top ? .top : .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5))
                if let hint {
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: Self.labelWidth, alignment: .leading)
            .padding(.top, top ? 3 : 0)
            content
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The study's token field: each value a capsule with its ×, and what adds one.
struct ChatTokens<Add: View>: View {
    let tokens: [(id: String, label: String)]
    let remove: (String) -> Void
    @ViewBuilder var add: Add

    var body: some View {
        WrapLayout(spacing: 4) {
            ForEach(tokens, id: \.id) { token in
                HStack(spacing: 3) {
                    Text(token.label).font(.system(size: 11)).lineLimit(1)
                    Button { remove(token.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(token.label)")
                }
                .padding(.leading, 7).padding(.trailing, 5).padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: .capsule)
            }
            add
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.14)))
    }
}

/// "+" that opens a searchable list: people for VIPs, your channels for
/// Muted and Watched.
struct ChatPickButton: View {
    let title: String
    let choices: [(id: String, label: String)]
    let empty: String
    let pick: (String, String) -> Void
    @State private var open = false
    @State private var query = ""

    private var shown: [(id: String, label: String)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let all = q.isEmpty ? choices : choices.filter { $0.label.localizedCaseInsensitiveContains(q) }
        return Array(all.prefix(80))
    }

    var body: some View {
        Button { open = true } label: {
            Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(SettingsTheme.accent)
                .frame(width: 18, height: 18)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Find", text: $query).textFieldStyle(.roundedBorder).font(.system(size: 12))
                if shown.isEmpty {
                    Text(empty).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.vertical, 6)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(shown, id: \.id) { c in
                                Button {
                                    pick(c.id, c.label)
                                    open = false
                                    query = ""
                                } label: {
                                    Text(c.label).font(.system(size: 12)).lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 6).padding(.vertical, 4)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }
            .padding(10)
            .frame(width: 240)
        }
    }
}

/// A value as the study draws it, bold, that opens its choices: the reply
/// clocks, quiet hours, the digest's time. `boxed` draws the study's field.
struct ChatValueMenu<Value: Hashable>: View {
    let label: String
    let value: String
    let choices: [(String, Value)]
    var boxed = false
    let pick: (Value) -> Void

    var body: some View {
        Menu {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, c in
                Button(c.0) { pick(c.1) }
            }
        } label: {
            HStack(spacing: 3) {
                Text(value).fontWeight(boxed ? .regular : .semibold).foregroundStyle(.primary)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, boxed ? 9 : 0)
            .frame(minWidth: boxed ? 70 : nil, minHeight: boxed ? 24 : nil, alignment: .leading)
            .background(boxed ? SettingsTheme.card : .clear, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(boxed ? Color.primary.opacity(0.14) : .clear))
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}
