import SwiftUI
import LunaDesign
import LunaCore
import AppKit

/// Settings → AI Tools → Agents: what is available. Claude Code and Codex,
/// each with its subscription (the CLI's own sign-in) and its API key, and
/// Apple Intelligence's status; what a key may spend a month. Which of them
/// the notch's chat uses is Settings → Assistant, and what runs a ticket is
/// Settings → Sessions → Start on this Mac: both read what is set up here.
struct AgentsPane: View {
    var setup: HarnessSetup = .shared
    var flash: (String) -> Void
    /// A snapshot's facts; nil reads the live ones.
    var facts: HarnessFacts? = nil
    var now: Date? = nil
    var apple: AppleAvailability = LiveAssistantSystem().apple

    /// The Add key / Edit sheet's choice.
    @State private var keySheet: HarnessChoice?
    @State private var managing: AssistantProvider?
    @Environment(\.colorScheme) private var scheme
    @Environment(AssistantSignIn.self) private var signIn
    @Environment(AgentSessionStore.self) private var sessions

    nonisolated static let subtitle = "How Claude Code and Codex are signed in or paid for. Which one the chat uses is in Settings → Assistant; what runs a ticket is in Settings → Sessions → Start on this Mac."
    nonisolated static let cardsNote = "Each ready row is its own choice wherever you pick an engine: Start on a ticket, a recipe, the composer, the chat. Set up both and choose each time."
    nonisolated static let keysNote = "Every run goes through the CLI, Claude Code or Codex, in the project's folder. A key only changes who pays: it stays in the Keychain, on this Mac, and is handed to its own CLI or to the chat, only where you picked it."
    nonisolated static let appleCardWarning = "Good for summaries, labels, estimates and small edits to one file. It struggles with long plans, changes across many files and reviewing a pull request."
    nonisolated static func appStoreLine(_ engine: HarnessEngine) -> String {
        "Needs Luna's direct build: the App Store build can't start \(engine.agentKind?.displayName ?? engine.name)."
    }

    private var liveFacts: HarnessFacts {
        facts ?? setup.facts(signIn: signIn.status, apple: apple)
    }

    var body: some View {
        let c = setup.choices(facts: liveFacts, now: now ?? Date())
        VStack(alignment: .leading, spacing: 18) {
            Text("\(Self.subtitle) \(c.readyLine)").font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, -14)
            VStack(alignment: .leading, spacing: 14) {
                heading("Agents")
                ForEach(HarnessEngine.allCases, id: \.self) { card($0, c) }
                note(Self.cardsNote).padding(.top, -4)
            }
            if c.facts.apiBilling {
                VStack(alignment: .leading, spacing: 6) {
                    heading("API spend")
                    spend(c)
                    note("A month, then the key rests until next month. Each key's use is counted only for runs set to its · API choice.")
                }
            }
            #if !APPSTORE
            if facts == nil, sessions.flags.isOn(.sessionsPro) { SkillsHomeSection(flash: flash) }
            #endif
            Text(Self.keysNote)
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
        }
        .task {
            guard facts == nil else { return }
            signIn.refresh(maxAge: 0)
        }
        .sheet(item: $keySheet) { choice in HarnessKeySheet(choice: choice, setup: setup, flash: flash) }
    }

    // MARK: - Agents

    private func card(_ engine: HarnessEngine, _ c: HarnessChoices) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HarnessMark(engine: engine, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(engine.name).font(.system(size: 13.5, weight: .semibold))
                        if c.startOn.engine == engine { defaultTag }
                        if engine == .apple { HarnessLighterPill() }
                    }
                    Text(Self.cardLine(engine, directBuild: c.facts.runsCLIs)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            // The subscription, then the key: the key's row is here whether or not
            // a ticket may run on it, as the chat uses it too.
            ForEach(engine.choices.filter { !$0.usesKey }) { choice in
                Divider()
                way(choice, c)
            }
            if let key = engine.choices.first(where: \.usesKey), let provider = key.provider {
                Divider()
                keyRow(key, provider, apiRuns: c.facts.apiBilling)
            }
            if engine == .apple {
                warning(bold: "Not as capable as Claude or Codex.",
                        rest: "\(Self.appleCardWarning) \(Self.asksLine(c.settings.biggerTickets))", learnMore: true)
                    .padding(.leading, 60).padding(.trailing, 14).padding(.bottom, 12)
            }
        }
        .background(SettingsTheme.card, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }

    /// Under the card's title; the App Store build says it can't start the CLIs.
    nonisolated static func cardLine(_ engine: HarnessEngine, directBuild: Bool) -> String {
        engine != .apple && !directBuild ? appStoreLine(engine) : engine.cardLine
    }

    /// The card warning's last sentence, as Bigger tickets is set.
    nonisolated static func asksLine(_ mode: HarnessSettings.BiggerTickets) -> String {
        mode == .ask ? "Luna asks before starting a big ticket on it." : "Luna starts big tickets on it without asking (Bigger tickets, in Settings → Sessions → Start on this Mac)."
    }

    /// A row's grey line: a set key adds where it is.
    nonisolated static func wayLine(_ choice: HarnessChoice, hasKey: Bool) -> String {
        choice.usesKey && hasKey ? "\(choice.line) · in the Keychain" : choice.line
    }

    /// The key row's grey line: what it pays for, which depends on whether a ticket may run on it.
    nonisolated static func keyLine(_ provider: AssistantProvider, apiRuns: Bool, hasKey: Bool) -> String {
        let name = provider == .claude ? "Claude Code" : "Codex"
        let chat = "For the notch's chat, when it's set to \(provider.displayName)'s API key (Settings → Assistant)."
        let runs = apiRuns ? " Also \(name) · API on a ticket, only where you pick it." : ""
        return "\(chat)\(runs)\(hasKey ? " · in the Keychain" : "")"
    }

    private func way(_ choice: HarnessChoice, _ c: HarnessChoices) -> some View {
        let r = c.readiness(choice)
        return HStack(spacing: 12) {
            Circle().fill(r.isReady ? Color(hex: "#14C37C") : Color(hex: "#C7C7CF")).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(choice.rowName)
                Text(choice.line).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HarnessReadyPill(readiness: r)
            if r != .directBuildOnly { wayAction(choice, r) }
        }
        .font(.system(size: 12.5))
        .padding(.leading, 60).padding(.trailing, 14).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    /// The API key: set or not, with Add key or Edit (the sheet tests it and removes it).
    private func keyRow(_ choice: HarnessChoice, _ provider: AssistantProvider, apiRuns: Bool) -> some View {
        let masked = setup.masked(provider)
        return HStack(spacing: 12) {
            Circle().fill(masked != nil ? Color(hex: "#14C37C") : Color(hex: "#C7C7CF")).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("\(provider.keyVendor) API key")
                    if let masked { Text(masked).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
                }
                Text(Self.keyLine(provider, apiRuns: apiRuns, hasKey: masked != nil))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if masked != nil { link("Edit") { keySheet = choice } } else { outlined("Add key") { keySheet = choice } }
        }
        .font(.system(size: 12.5))
        .padding(.leading, 60).padding(.trailing, 14).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func wayAction(_ choice: HarnessChoice, _ r: HarnessReadiness) -> some View {
        switch choice.payment {
        case .subscription:
            if let p = choice.provider {
                link("Manage") { managing = p }
                    .popover(isPresented: Binding(get: { managing == p }, set: { if !$0, managing == p { managing = nil } }),
                             arrowEdge: .bottom) { manage(p) }
            }
        case .perToken:
            EmptyView()
        case .free:
            if !r.isReady { link("Open Settings") { AssistantPane.openAppleIntelligenceSettings() } }
        }
    }

    /// Manage: what the CLI said of its sign-in, and how to change it, in Terminal.
    private func manage(_ p: AssistantProvider) -> some View {
        let status = (facts?.signIn ?? signIn.status)[p] ?? .unknown
        return VStack(alignment: .leading, spacing: 8) {
            Text(p.cliName).font(.system(size: 13, weight: .semibold))
            Text(AssistantPane.signInLine(status, p)).font(.system(size: 12)).foregroundStyle(.secondary)
            Text(Self.signInHelp(p)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.signInCommand(p), forType: .string)
                    flash("✓ Copied \(Self.signInCommand(p)).")
                }
                Button("Open Terminal") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                }
                Button("Check again") { signIn.refresh(maxAge: 0) }
            }
            .controlSize(.small)
        }
        .padding(14).frame(width: 320, alignment: .leading)
    }

    nonisolated static func signInCommand(_ p: AssistantProvider) -> String { p == .claude ? "claude" : "codex login" }

    nonisolated static func signInHelp(_ p: AssistantProvider) -> String {
        p == .claude
            ? "To sign in, or as someone else, run claude in Terminal and type /login. Luna never sees the sign-in; it asks Claude Code whether it has one."
            : "To sign in, or as someone else, run codex login in Terminal. Luna never sees the sign-in; it reads whether Codex has one."
    }

    // MARK: - API spend

    private func spend(_ c: HarnessChoices) -> some View {
        VStack(spacing: 0) {
            field("API spend", hint: "the · API choices") {
                spendFields(c)
            }
        }
        .background(SettingsTheme.card, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }

    /// One field per key set up; with none, the amount a new key starts with.
    @ViewBuilder
    private func spendFields(_ c: HarnessChoices) -> some View {
        let keyed = AssistantProvider.allCases.filter { setup.hasKey($0) }
        if keyed.isEmpty {
            dollarBox(Text(HarnessChoices.dollars(HarnessSettings.defaultMonthlyLimit)).foregroundStyle(.secondary))
                .help("Each key starts at this; set it as you add one.")
        } else {
            ForEach(keyed, id: \.self) { p in
                HStack(spacing: 5) {
                    if keyed.count > 1 { HarnessMark(engine: p == .claude ? .claude : .codex, size: 12) }
                    dollarBox(TextField("", value: Binding(get: { c.settings.limit(for: p) },
                                                           set: { v in setup.edit { $0.setLimit(v, for: p) } }),
                                        format: .number.precision(.fractionLength(0...2)))
                        .textFieldStyle(.plain).frame(width: 40)
                        .accessibilityLabel("\(p == .claude ? "Claude Code" : "Codex") · API monthly limit, dollars"))
                }
            }
        }
    }

    private func dollarBox(_ content: some View) -> some View {
        HStack(spacing: 1) {
            Text("$")
            content
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9).frame(height: 24)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
        .fixedSize()
    }

    // MARK: - Pieces

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
    }

    private var defaultTag: some View {
        Text("DEFAULT").font(.system(size: 10, weight: .bold)).tracking(0.2)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(SettingsTheme.accent)
            .background(SettingsTheme.accent.opacity(0.12), in: .rect(cornerRadius: 4, style: .continuous))
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
    }

    /// The study's white button with a hairline.
    private func outlined(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12)).padding(.horizontal, 11).frame(height: 26)
                .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).fixedSize()
    }

    private func field<Content: View>(_ label: String, hint: String? = nil,
                                      @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .frame(width: 150, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func warning(bold: String, rest: String, learnMore: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HarnessInk.amberGlyph(scheme)).padding(.top, 1)
                .accessibilityLabel("Warning")
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Text(bold).bold()) \(rest)")
                    .font(.system(size: 11.5)).foregroundStyle(HarnessInk.warnText(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if learnMore { HarnessLearnMoreLink() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(HarnessInk.warnBox(scheme), in: .rect(cornerRadius: 9, style: .continuous))
    }
}

#if !APPSTORE
/// One home for skills (Labs: Session tools): `~/.agents/skills` linked into
/// each CLI's own skills folder, from the click on a plan shown first.
private struct SkillsHomeSection: View {
    var flash: (String) -> Void
    @State private var shown: [AgentSync.Step]?
    @State private var unlinking: [URL]?
    @State private var made = 0
    @State private var skills = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ONE HOME FOR SKILLS").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).kerning(0.5)
            HStack(alignment: .firstTextBaseline) {
                Text(skills == 0 ? "Put a skill in ~/.agents/skills and link it into Claude Code and Codex from here."
                     : "\(skills) skill\(skills == 1 ? "" : "s") in ~/.agents/skills · \(made) link\(made == 1 ? "" : "s") made by Luna")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Link…") { shown = AgentSync.live?.plan() }.disabled(skills == 0)
                Button("Unlink…") { unlinking = AgentSync.live?.unlinkPlan() }.disabled(made == 0)
            }
        }
        .task { refresh() }
        .sheet(isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } })) {
            if let plan = shown, let sync = AgentSync.live {
                SkillLinksSheet(title: "Link ~/.agents/skills into each CLI?",
                                note: "Each line is a link Luna would make; a folder or link of your own is left as it is. The record of Luna's links is backed up first, and nothing is linked if a place is taken meanwhile.",
                                lines: plan.map { $0.line(home: sync.home) }, action: "Link",
                                cancel: { shown = nil }) {
                    do { try sync.link(plan); flash("Linked.") } catch { flash("❌ \(error.localizedDescription)") }
                    shown = nil; refresh()
                }
            }
        }
        .sheet(isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } })) {
            if let links = unlinking, let sync = AgentSync.live {
                SkillLinksSheet(title: "Remove the links Luna made?",
                                note: "Only links Luna made that still point into ~/.agents/skills go; the skills themselves stay.",
                                lines: links.map { "− " + AgentSync.tilde($0, home: sync.home) }, action: "Unlink",
                                cancel: { unlinking = nil }) {
                    do { try sync.unlink(); flash("Unlinked.") } catch { flash("❌ \(error.localizedDescription)") }
                    unlinking = nil; refresh()
                }
            }
        }
    }

    private func refresh() {
        guard let sync = AgentSync.live else { return }
        skills = sync.skills.count
        made = sync.unlinkPlan().count
    }
}

private struct SkillLinksSheet: View {
    let title: String
    let note: String
    let lines: [String]
    let action: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .foregroundStyle(line.hasPrefix("!") ? Color.secondary : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
            }
            .frame(height: 220)
            .background(SettingsTheme.tile, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(action, action: confirm).disabled(!lines.contains { $0.hasPrefix("+") || $0.hasPrefix("−") })
            }
        }
        .padding(18).frame(width: 560)
    }
}
#endif
