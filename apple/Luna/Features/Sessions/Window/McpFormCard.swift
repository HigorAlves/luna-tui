import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// An MCP server's form in the thread (docs/design/agents/agents-page.html#composer):
/// its fields from the server's schema, checked before Send; a secret field
/// masked. The values live only in this card and leave with it.
struct McpFormCard: View {
    let form: McpForm
    let onAnswer: (McpForm.Answer) -> Void
    @State private var values: [String: McpForm.Value] = [:]
    @State private var tried = false

    var body: some View {
        let problems = form.problems(values)
        VStack(alignment: .leading, spacing: 10) {
            Label("\(form.server) asks for input", systemImage: "list.bullet.rectangle").font(.system(size: 13, weight: .semibold))
            if let title = form.title { Text(title).font(.system(size: 12.5, weight: .medium)) }
            if !form.message.isEmpty { Text(form.message).font(.system(size: 12.5)).foregroundStyle(.secondary).textSelection(.enabled) }
            if let url = form.url {
                Button("Open \(url.host ?? "the link")", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(url) }
                    .controlSize(.small)
            }
            ForEach(form.fields) { field in
                VStack(alignment: .leading, spacing: 3) {
                    Text(field.title + (field.required ? " *" : "")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    input(field)
                    if let detail = field.detail { Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary) }
                    if tried, let problem = problems[field.key] {
                        Text(problem).font(.system(size: 11)).foregroundStyle(Color(hex: BotState.error.hex))
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { onAnswer(.cancel) }
                Button("Decline") { onAnswer(.decline) }
                Button(form.url == nil ? "Send" : "Done") {
                    tried = true
                    guard problems.isEmpty else { return }
                    onAnswer(.accept(form.content(values)))
                }
                .buttonStyle(.borderedProminent).tint(SettingsTheme.accent)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: BotState.question.hex).opacity(0.6)))
        .onAppear { values = form.defaults }
    }

    @ViewBuilder private func input(_ field: McpForm.Field) -> some View {
        switch field.kind {
        case .text:
            let text = Binding<String>(get: { if case .text(let s)? = values[field.key] { s } else { "" } },
                                       set: { values[field.key] = .text($0) })
            if field.secret { SecureField("", text: text).textFieldStyle(.roundedBorder) }
            else { TextField("", text: text).textFieldStyle(.roundedBorder) }
        case .number(let integer, _, _):
            TextField("", text: Binding<String>(
                get: { if case .number(let n)? = values[field.key] { integer ? String(Int(n)) : String(n) } else { "" } },
                set: { values[field.key] = Double($0).map(McpForm.Value.number) }))
                .textFieldStyle(.roundedBorder).frame(maxWidth: 160)
        case .boolean:
            Toggle("", isOn: Binding(get: { if case .flag(let b)? = values[field.key] { b } else { false } },
                                     set: { values[field.key] = .flag($0) })).labelsHidden().toggleStyle(.checkbox)
        case .choice(let options, false):
            Picker("", selection: Binding<String>(get: { if case .text(let s)? = values[field.key] { s } else { "" } },
                                                  set: { values[field.key] = .text($0) })) {
                Text("Choose…").tag("")
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            }
            .labelsHidden().fixedSize()
        case .choice(let options, true):
            ForEach(options, id: \.value) { option in
                Toggle(option.title, isOn: Binding(
                    get: { if case .picks(let a)? = values[field.key] { a.contains(option.value) } else { false } },
                    set: { on in
                        var a: [String] = if case .picks(let a)? = values[field.key] { a } else { [] }
                        if on { a.append(option.value) } else { a.removeAll { $0 == option.value } }
                        values[field.key] = .picks(a)
                    })).toggleStyle(.checkbox)
            }
        }
    }
}
