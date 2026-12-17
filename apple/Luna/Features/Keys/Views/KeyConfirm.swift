import SwiftUI
import LunaDesign

/// What a key asks before it acts, as the confirmations are drawn: the
/// question, its facts, Cancel and the verb with their keys. A prompt y alone
/// answers has no default action: ↩ does nothing in it.
struct KeyConfirm: View {
    let desk: KeyDesk
    let prompt: KeyPrompt
    @Environment(\.keyRouter) private var router
    @FocusState private var focused: Bool

    var body: some View {
        GitSheetFrame(title: prompt.question) {
            ForEach(prompt.facts, id: \.label) { fact in
                HStack(alignment: .firstTextBaseline) {
                    Text(fact.label).foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(fact.value).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
            }
            switch prompt.body {
            case .none: EmptyView()
            case .text(let words):
                // The task sheet's description box.
                TextField(words.hint, text: text, axis: .vertical).textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(3...10)
                    .padding(.horizontal, 11).padding(.vertical, 9)
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                    .overlayField($focused, router).fieldKeys(FieldKeys.submit, router) { desk.promptTake($0); return true }
            case .pick(let pick):
                if let label = pick.search.prompt {
                    KeyField(symbol: "magnifyingglass", prompt: label, text: text, onKey: { desk.promptTake($0); return true })
                }
                if let status = pick.status { Text(status).font(.system(size: 11)).foregroundStyle(.secondary) }
                list(Self.rows(pick, shown: prompt.shownOptions))
            case .rows(let rows):
                list(Self.rows(rows))
                HStack(spacing: 12) {
                    if rows.rows.contains(where: { $0.values.isEmpty }) { KeyHint(key: "space", verb: "tick"); KeyHint(key: "a", verb: "all") }
                    if rows.rows.contains(where: { !$0.values.isEmpty }) { KeyHint(key: "←→", verb: "change") }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            GitSheetFailure(text: prompt.problem)
            HStack(spacing: 6) {
                Spacer()
                Button { desk.cancelPrompt(shown: prompt) } label: { HStack(spacing: 6) { Text("Cancel"); InspectorKeycap(keys: Self.cancelKey(prompt)) } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey)).keyStop(desk.stop == .cancel)
                let verbs = Self.verbs(prompt)
                if verbs.isEmpty {
                    Button { desk.answerPrompt(shown: prompt) } label: {
                        HStack(spacing: 6) {
                            Text(prompt.verb)
                            ForEach(Self.keys(prompt), id: \.self) { InspectorKeycap(keys: $0, onAccent: prompt.tone == .plain, ink: prompt.tone == .red ? InspectorInk.removed : nil) }
                        }
                    }
                    .buttonStyle(InspectorButtonStyle(tone: prompt.tone == .red ? .grey : .primary, ink: prompt.tone == .red ? InspectorInk.removed : nil))
                    .keyStop(desk.stop == .verb)
                } else {
                    // Each answer is a button of its own, the one under the cursor the primary.
                    ForEach(Array(verbs.enumerated()).reversed(), id: \.element.id) { i, option in
                        let on = i == prompt.cursor
                        Button { desk.answerPrompt(shown: prompt, with: i) } label: {
                            HStack(spacing: 6) { Text(option.verb ?? option.title); if let key = option.key { InspectorKeycap(keys: String(key), onAccent: on) } }
                        }
                        .buttonStyle(InspectorButtonStyle(tone: on ? .primary : .grey))
                        .keyStop(on && desk.stop == .verb)
                    }
                }
            }
            .padding(.top, 4)
        }
        .keyCard()
        // ⇥ round to the field again.
        .onChange(of: desk.stop) { _, stop in if stop == nil, prompt.hasField { router?.callField() } }
    }

    private var text: Binding<String> { Binding(get: { desk.promptText }, set: { desk.promptText = $0 }) }

    /// What answers it, a cap each on its button; none where each row has its own.
    nonisolated static func keys(_ prompt: KeyPrompt) -> [String] {
        switch prompt.body {
        case .none: prompt.accepts == .yOnly ? ["y"] : ["y", "↩"]
        case .pick where prompt.accepts == .yOnly: []
        case .rows where prompt.accepts == .yOnly: ["y"]
        case .text, .pick, .rows: ["↩"]
        }
    }

    /// A list its rows' keys alone answer: a button for each, in its words.
    nonisolated static func verbs(_ prompt: KeyPrompt) -> [KeyPrompt.Option] {
        guard case .pick(let pick) = prompt.body, prompt.accepts == .yOnly, pick.options.count <= 2 else { return [] }
        return pick.options
    }

    /// The key that says no, where n is no answer.
    nonisolated static func cancelKey(_ prompt: KeyPrompt) -> String { prompt.declines ? "n" : "esc" }

    /// The list's rows: each with its own key, or its digit where ↩ answers and no field has the digits.
    nonisolated static func rows(_ pick: KeyPrompt.Pick, shown: [KeyPrompt.Option]) -> [PopoverListRow] {
        let keyed = pick.options.contains { $0.key != nil }
        return shown.enumerated().map { i, option in
            PopoverListRow(id: option.id, title: option.title, detail: option.detail, off: option.off,
                           keycap: option.key.map(String.init) ?? (!keyed && pick.search == .none && i < 9 ? "\(i + 1)" : nil))
        }
    }

    nonisolated static func rows(_ rows: KeyPrompt.Rows) -> [PopoverListRow] {
        rows.rows.map { row in
            PopoverListRow(id: row.id, title: row.title, detail: row.detail, ticked: row.values.isEmpty ? row.chosen != 0 : nil,
                           value: row.values.indices.contains(row.chosen) ? row.values[row.chosen].title : nil)
        }
    }

    @ViewBuilder private func list(_ rows: [PopoverListRow]) -> some View {
        if rows.isEmpty {
            Text("Nothing matches").foregroundStyle(.secondary)
        } else if rows.count > PopoverList<EmptyView>.scrollsPast {
            ScrollViewReader { scroller in
                ScrollView { lines(rows) }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 320)
                    .onChange(of: prompt.cursor) { _, cursor in if let cursor { scroller.scrollTo(cursor) } }
            }
        } else {
            lines(rows)
        }
    }

    private func lines(_ rows: [PopoverListRow]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                PopoverRowView(row: row, on: i == prompt.cursor, highlighted: false, marksPick: false) { desk.pick(i) }.id(i)
            }
        }
        // The rows' own inset, out to the frame's edge and back.
        .padding(.horizontal, -10)
    }
}

private extension View {
    /// The system's own ring on the button ⇥ is on.
    func keyStop(_ on: Bool) -> some View {
        overlay { if on { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2) } }
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}
