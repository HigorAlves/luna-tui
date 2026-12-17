import SwiftUI
import LunaDesign
import LunaCore
import BuddyEngine

/// Add Claude Code · API / Add Codex · API, as `HarnessKeySheet.dc.html`
/// draws it: the key (secure) and Test, what the provider said, where the
/// key is kept and who sends it; the model and the monthly limit; the two
/// choices side by side; "Your subscription stays as it is." Edit opens the
/// same sheet on a set key (empty keeps it), with Remove after a confirmation.
/// The key is the Assistant's too: one per provider.
struct HarnessKeySheet: View {
    @Environment(AgentCatalog.self) private var agents
    let choice: HarnessChoice
    var setup: HarnessSetup = .shared
    var flash: (String) -> Void = { _ in }
    var transport: HarnessKeyCheck.Transport = HarnessKeyCheck.live

    @State private var key: String
    @State private var verdict: HarnessKeyCheck.Verdict?
    @State private var testing = false
    @State private var limit: Double
    @State private var model: String?
    @State private var modelsOpen = false
    @State private var confirmsRemove = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(choice: HarnessChoice, setup: HarnessSetup = .shared, flash: @escaping (String) -> Void = { _ in },
         transport: @escaping HarnessKeyCheck.Transport = HarnessKeyCheck.live,
         key: String = "", verdict: HarnessKeyCheck.Verdict? = nil) {
        self.choice = choice; self.setup = setup; self.flash = flash; self.transport = transport
        let p = choice.provider ?? .claude
        _key = State(initialValue: key)
        _verdict = State(initialValue: verdict)
        _limit = State(initialValue: setup.settings.limit(for: p))
        _model = State(initialValue: setup.settings.model(for: p))
    }

    private var provider: AssistantProvider { choice.provider ?? .claude }
    private var editing: Bool { setup.hasKey(provider) }
    private var cli: String { provider.cliName }
    private var subscription: HarnessChoice { choice.paying(.subscription) }

    nonisolated static func title(_ c: HarnessChoice, editing: Bool) -> String { "\(editing ? "Edit" : "Add") \(c.name)" }

    nonisolated static func line(_ c: HarnessChoice) -> String {
        let engine = c.engine == .claude ? "Claude" : "Codex"
        return "A second \(engine) choice beside your subscription, in every engine menu. \(c.provider?.cliName ?? engine) still runs it."
    }

    nonisolated static func keptLine(_ p: AssistantProvider) -> String {
        "Kept in the Keychain. Only \(p.cliName) sends it, and only to \(p.keyVendor). The Assistant uses the same key."
    }

    nonisolated static func getKeyURL(_ p: AssistantProvider) -> URL {
        URL(string: p == .claude ? "https://console.anthropic.com/settings/keys" : "https://platform.openai.com/api-keys")!
    }

    /// The comparison's rows: what differs between the subscription and the key.
    nonisolated static func comparison(_ p: AssistantProvider) -> [(String, String, String)] {
        [("Runs on", p.cliName, p.cliName),
         ("Signed in by", "\(p.cliName)'s own sign-in", "This key, from the Keychain"),
         ("Paid by", "Your plan's monthly price", "Each token, to your account"),
         ("Stops at", "Your plan's usage limits", "The monthly limit you set")]
    }

    /// Add is open once there's a key of the right shape, or, editing, none (kept as is).
    nonisolated static func canSave(key: String, provider: AssistantProvider, editing: Bool) -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { return editing }
        return HarnessKeyCheck.shapeProblem(k, provider: provider) == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HarnessMark(engine: choice.engine, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.title(choice, editing: editing)).font(.system(size: 15, weight: .bold))
                    Text(Self.line(choice)).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)

            VStack(alignment: .leading, spacing: 16) {
                keyField
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        label("Model")
                        modelMenu
                        help("A project or a ticket can pick another.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                        label("Monthly limit")
                        HStack(spacing: 1) {
                            Text("$")
                            TextField("", value: $limit, format: .number.precision(.fractionLength(0...2))).textFieldStyle(.plain)
                                .accessibilityLabel("Monthly limit, dollars")
                        }
                        .font(.system(size: 12.5)).padding(.horizontal, 10).frame(height: 30)
                        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.16)))
                        help("At the limit, the key rests.")
                    }
                    .frame(width: 180)
                }
                VStack(alignment: .leading, spacing: 5) {
                    label("The two \(choice.engine == .claude ? "Claude" : "Codex") choices")
                    comparisonTable
                }
            }
            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 18)

            Divider()
            HStack(spacing: 8) {
                Text("Your subscription stays as it is.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if editing {
                    Button("Remove…", role: .destructive) { confirmsRemove = true }
                }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing ? "Save" : "Add") { save() }
                    .buttonStyle(.borderedProminent).tint(SettingsTheme.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!Self.canSave(key: key, provider: provider, editing: editing))
            }
            .controlSize(.regular)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .background(SettingsTheme.tile)
        }
        .frame(width: 560)
        .alert("Remove the \(provider.keyVendor) key?", isPresented: $confirmsRemove) {
            Button("Remove", role: .destructive) {
                setup.removeKey(provider)
                flash("✓ \(choice.name) removed. The key is out of the Keychain.")
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(choice.name) stops being a choice, and the Assistant loses the same key. Tickets set to it move to the fallback, or wait. Nothing changes at \(provider.keyVendor).")
        }
    }

    private var keyField: some View {
        VStack(alignment: .leading, spacing: 5) {
            label("API key")
            HStack(spacing: 8) {
                SecureField(editing ? "\(setup.masked(provider) ?? "") · leave empty to keep it" : (provider == .claude ? "sk-ant-…" : "sk-…"),
                            text: $key)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 30)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.16)))
                    .onChange(of: key) { verdict = nil }
                    .accessibilityLabel("API key")
                Button(testing ? "Testing…" : "Test") { test() }
                    .disabled(testing || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let verdict {
                HStack(spacing: 5) {
                    Image(systemName: verdict == .works ? "checkmark" : "xmark.octagon").font(.system(size: 10, weight: .bold))
                    Text(verdict.line).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
                .foregroundStyle(verdict == .works ? HarnessInk.green(scheme) : Color(hex: BotState.error.hex))
                .padding(.top, 1)
            }
            HStack(spacing: 4) {
                Text(Self.keptLine(provider))
                Link("Get a key", destination: Self.getKeyURL(provider)).foregroundStyle(SettingsTheme.accent)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var modelMenu: some View {
        let kind = choice.agentKind ?? .claudeCode
        let models = agents.models(for: kind).filter { $0.id != "default" }
        let name = model.flatMap { m in models.first { $0.id == m }.map(ModelNames.label) ?? m } ?? "\(cli)'s default"
        return Button { modelsOpen.toggle() } label: {
            HStack {
                Text(name)
                Spacer()
                Image(systemName: ComposerChip<EmptyView>.chevron(open: modelsOpen)).font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12.5)).padding(.horizontal, 10).frame(height: 28)
            .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model").accessibilityValue(name)
        .popover(isPresented: $modelsOpen, arrowEdge: .bottom) {
            PopoverList(title: "Model", titleDetail: choice.name,
                        rows: [PopoverListRow(id: "default", title: "\(cli)'s default", detail: "Whatever \(cli) runs when it isn't told")]
                            + models.map { PopoverListRow(id: $0.id, title: ModelNames.label($0), detail: $0.description) },
                        chosen: model ?? "default", width: 320,
                        onPick: { id in model = id == "default" ? nil : id; modelsOpen = false })
        }
    }

    private var comparisonTable: some View {
        let rows = Self.comparison(provider)
        return Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                cell("", head: true); cell(subscription.name, head: true); cell(choice.name, head: true)
            }
            ForEach(rows, id: \.0) { r in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    cell(r.0, key: true); cell(r.1); cell(r.2)
                }
            }
        }
        .font(.system(size: 11.5))
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func cell(_ text: String, head: Bool = false, key: Bool = false) -> some View {
        Text(text).fontWeight(head ? .semibold : .regular)
            .foregroundStyle(key ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(head ? SettingsTheme.tile : .clear)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold))
    }

    private func help(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func test() {
        testing = true
        let k = key, p = provider, t = transport
        Task {
            let v = await HarnessKeyCheck.check(k, provider: p, transport: t)
            verdict = v
            testing = false
        }
    }

    private func save() {
        let p = provider, was = editing
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !k.isEmpty { setup.saveKey(k, for: p) }
        setup.edit { $0.setLimit(limit, for: p); $0.setModel(model, for: p) }
        flash(was && k.isEmpty ? "✓ \(choice.name) saved." : "✓ \(choice.name) is set up. The key is in the Keychain.")
        dismiss()
    }
}
