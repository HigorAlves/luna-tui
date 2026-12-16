import SwiftUI
import LunaDesign
import LunaCore
import AppKit
import LunaMachine
import BuddyEngine

/// Settings → Integrations → Luna machine, composed from GitHubSettings'
/// parts in one column: whether it answers and what stops it, where it is and
/// its token, and, for a machine on this Mac in the direct build, the commands
/// that start, stop and update it. Everything runs and is sent from a click.
struct MachinePane: View {
    var flash: (String) -> Void
    var settings: MachineSettings = .shared
    #if !APPSTORE
    var lifecycle: MachineLifecycle = .shared
    /// The connection, or a snapshot's.
    var link: Link = .live
    #endif

    @State private var removing = false
    @FocusState private var pasteFocused: Bool
    /// Whether a machine is set up, and whether it can be changed now; a snapshot's own.
    var groupState: MachineGroupState?
    /// `settings/machine`'s desk; a snapshot's own.
    var wide: SettingsAreaDesk?
    private var group: MachineGroupState { groupState ?? MachinePanes.groupState }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sentence)
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            card
            if !shownProblems.isEmpty { problems(shownProblems) }

            SettingsSectionHeader(title: "Connection", symbol: "network").padding(.top, 4)
            SettingsCard {
                addressRow
                tokenRow
                testRow
            }
            SettingsFootnote(text: tokenFootnote)
            // The Inbox's notices moved to Settings → Machine → Inbox.
            MachineOpsSettings()
            if group.isShown { MachineWideForm(desk: wide ?? MachinePanes.machineWide, off: group.off) }

            #if !APPSTORE
            if !settings.sandboxed {
                SettingsSectionHeader(title: "Runs on this Mac", symbol: "desktopcomputer").padding(.top, 10)
                if settings.hasLifecycle {
                    MachineLifecycleCard(lifecycle: lifecycle, flash: flash, answers: link.status() == .live || link.reach() == .answers)
                    SettingsFootnote(text: "Each runs only from its button, as the command shown, in the folder you chose, with this app's environment and the "
                        + "folder's .env: a value you export in your shell isn't seen. Stopping keeps the Harness's data.")
                } else if settings.label.isEmpty {
                    SettingsFootnote(text: "Off: the address can't be used.")
                } else {
                    SettingsFootnote(text: "This Harness isn't on this Mac: start, stop and update it where it runs.")
                }
            }
            #endif
        }
        .onAppear {
            settings.readToken()
            #if !APPSTORE
            lifecycle.look()
            #endif
        }
        .onDisappear { settings.leave() }
        #if !APPSTORE
        // What it said before it went isn't what it says now.
        .onChange(of: link.status()) { _, now in if now != .live { settings.forgetAnswer() } }
        #endif
        .sheet(isPresented: $removing) {
            GitSheetFrame(title: "Remove the token for \(settings.label)?") {
                Text("Luna takes it out of the Keychain and can't reach that Harness until you paste one again.")
                    .foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                YesNoButtons(verb: "Remove", no: { removing = false }) {
                    removing = false
                    settings.removeToken()
                    flash("Token removed.")
                }
            }
        }
    }

    private var sentence: String {
        settings.sandboxed
            ? "Where Luna's backend runs. This build keeps its address and token, and asks it when you press Test; its work shows in Luna's direct build."
            : "Where Luna's backend runs. Luna draws what it reads and decides; it does the work."
    }

    // MARK: The machine

    #if !APPSTORE
    /// What the pane reads of the connection.
    @MainActor struct Link {
        var status: () -> MachineConnection.Status
        var reach: () -> MachineClient.Reach
        var health: () -> MachineHealth?
        var reposDir: () -> String?
        var reconnect: () -> Void = {}

        static var live: Link { live() }

        static func live(_ connection: MachineConnection = .shared) -> Link {
            Link(status: { connection.status }, reach: { connection.reach },
                 health: { connection.health }, reposDir: { connection.reposDir }, reconnect: { connection.reconnect() })
        }
    }
    #endif

    /// The machine's problems: as it says them while connected, else as the last Test heard them.
    private var shownProblems: [String] {
        #if !APPSTORE
        if !settings.sandboxed, let health = link.health() { return health.problems ?? [] }
        #endif
        return settings.problems
    }

    @ViewBuilder private var card: some View {
        #if APPSTORE
        asked
        #else
        if settings.sandboxed { asked } else { connected }
        #endif
    }

    /// The App Store build only asks: what the last Test came to.
    private var asked: some View {
        MachineCard(pill: settings.pill, isLive: settings.answered, detail: settings.detail, why: nil,
                    isQuiet: settings.check == .none || settings.check == .asking) { EmptyView() }
    }

    #if !APPSTORE
    private var connected: some View {
        let status = link.status()
        return MachineCard(pill: Self.pill(status, link.reach()), isLive: status == .live,
                           detail: Self.detail(settings.label, version: link.health()?.version, reposDir: link.reposDir() ?? settings.reposDir),
                           why: down(status), isQuiet: status == .off) {
            if status != .live {
                Button("Connect again") { link.reconnect() }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
                    .disabled(status == .off)
                    .help(status == .off ? "Off: nothing in Luna uses the Harness now" : "Tries it now instead of waiting")
            }
        }
    }

    private func down(_ status: MachineConnection.Status) -> String? { if case .down(let why) = status { why } else { nil } }

    /// "Connected", "Not reachable"; a machine that refused or can't work is there all the same.
    nonisolated static func pill(_ status: MachineConnection.Status, _ reach: MachineClient.Reach) -> String {
        guard case .down = status else { return status == .live ? "Connected" : status == .connecting ? "Connecting…" : "Off" }
        switch reach {
        case .answers: return "Running, not connected"
        case .silent: return "Not reachable"
        case .unknown: return "Not connected"
        }
    }
    #endif

    /// "127.0.0.1:4318 · version 1.4.0 · repositories under ~/Developer".
    nonisolated static func detail(_ label: String, version: String?, reposDir: String?) -> String {
        [label.isEmpty ? "No address that can be used" : label, version.map { "version " + $0 },
         reposDir.map { "repositories under " + ($0 as NSString).abbreviatingWithTildeInPath }].compactMap { $0 }.joined(separator: " · ")
    }

    private func problems(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(list, id: \.self) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                        .foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                    Text(problem).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("The Harness's problems: " + list.joined(separator: ". "))
    }

    // MARK: Connection

    private var addressRow: some View {
        ChatSettingsRow("Address", hint: "http on this Mac, https elsewhere", top: true) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    TextField("http://127.0.0.1:4318", text: Bindable(settings).draft)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                        .onSubmit(save)
                        .accessibilityLabel("Address")
                    Button("Save", action: save)
                        .buttonStyle(InspectorButtonStyle(tone: settings.canSave && settings.pasting == nil ? .primary : .grey))
                        .disabled(!settings.canSave)
                }
                if let problem = settings.problem {
                    Text(problem.message).font(.system(size: 11)).foregroundStyle(InspectorInk.removed)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(settings.canSave ? "Saving it forgets what the Harness before said." : "Off: this is the address kept")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if settings.endpoint != .success(.default) {
                    Button("Use this Mac's, 127.0.0.1:4318") { settings.useThisMac() }
                        .buttonStyle(InspectorButtonStyle(tone: .plain, height: 20, size: 11, ink: SettingsTheme.accent))
                        .padding(.leading, -6)
                }
            }
        }
    }

    private func save() {
        guard settings.canSave else { return }
        settings.save()
        flash("Address saved.")
    }

    private var tokenRow: some View {
        ChatSettingsRow("Token", hint: settings.takesPasted ? "The Harness's own" : nil, top: settings.pasting != nil || settings.off != nil) {
            if let target = settings.pasting {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        SecureField("Paste its token", text: Bindable(settings).pasteText).textFieldStyle(.roundedBorder)
                            .focused($pasteFocused).onAppear { pasteFocused = true }
                            .onSubmit(keep).disabled(settings.check == .asking).accessibilityLabel("Token of \(target.label)")
                        Button("Cancel") { settings.cancelPasting() }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    }
                    // Its own row: the host it goes to is never cut to nothing.
                    Button(action: keep) {
                        Text(settings.check == .asking ? "Testing…" : "Test and keep for \(target.label)…").lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(InspectorButtonStyle(tone: .primary, fullWidth: true))
                    .disabled(!canKeep)
                    .help(canKeep ? "Asks \(target.label) with it once, and keeps it if that Harness takes it" : whyNotKeep)
                    if !canKeep { offLine(whyNotKeep) }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(settings.tokenWords).font(.system(size: 12)).foregroundStyle(settings.hasToken ? .primary : .secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.disabled)
                        Spacer(minLength: 8)
                        if settings.takesPasted {
                            if settings.hasToken {
                                Button("Remove…") { removing = true }.buttonStyle(InspectorButtonStyle(tone: .grey, ink: InspectorInk.removed))
                            }
                            Button(settings.hasToken ? "Replace" : "Paste a token") { settings.startPasting() }
                                .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(settings.off != nil)
                        }
                    }
                    if settings.takesPasted, let off = settings.off { offLine(off) }
                }
            }
        }
    }

    private var canKeep: Bool {
        settings.off == nil && settings.check != .asking && !settings.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var whyNotKeep: String { settings.off ?? (settings.check == .asking ? "Off: testing it now" : "Off: paste a token first") }

    private func offLine(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private func keep() {
        guard let keeping = settings.keep() else { return }
        Task { if await keeping.value { flash("Token kept.") } }
    }

    private var testRow: some View {
        ChatSettingsRow("Test") {
            if let off = settings.off {
                offLine(off)
            } else {
                switch settings.check {
                case .none:
                    Text("Asks the Harness for its health").font(.system(size: 12)).foregroundStyle(.secondary)
                case .asking:
                    ProgressView().controlSize(.small)
                    Text("Asking \(settings.label)…").font(.system(size: 12)).foregroundStyle(.secondary)
                case .answered(let ok, let version):
                    dot(ok ? InspectorInk.added : InspectorInk.approval)
                    Text(MachineSettings.answer(ok: ok, version: version, problems: settings.problems.count)).font(.system(size: 12))
                case .failed(let why):
                    dot(InspectorInk.removed)
                    Text(why).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            Button(settings.check == .asking ? "Testing…" : "Test") { Task { await settings.test() } }
                .buttonStyle(InspectorButtonStyle(tone: .grey))
                .disabled(settings.check == .asking || settings.off != nil)
        }
    }

    private func dot(_ ink: Color) -> some View {
        Circle().fill(ink).frame(width: 8, height: 8).accessibilityHidden(true)
    }

    private var tokenFootnote: String {
        settings.takesPasted
            ? "Nothing is kept until the Harness takes it. It then stays in this Mac's Keychain, is sent to that Harness only, and never reaches an agent. One kept "
                + "for an earlier address stays until you set that address again and remove it."
            : "Luna reads the Harness's token at each request and never copies it. It goes to this Mac only, and never to an agent."
    }
}

extension MachineSettings {
    /// "machine.example.com:8443"; empty while the address kept can't be used.
    var label: String { (try? endpoint.get().label) ?? "" }
    var hasToken: Bool {
        switch token {
        case .environment, .file, .pasted: true
        case .missing, .none, .unknown: false
        }
    }
    var answered: Bool { if case .answered(let ok, _) = check { ok } else { false } }

    /// The token's row; never the token.
    var tokenWords: String {
        switch token {
        case .environment: "From MACHINE_API_TOKEN, as Luna was started"
        case .file(let path): "From " + (path as NSString).abbreviatingWithTildeInPath
        case .missing(let path): "Not at \((path as NSString).abbreviatingWithTildeInPath) yet: start the Harness once"
        case .pasted(let last4): last4.map { "•••• " + $0 } ?? "••••"
        case .none(let host): "None for \(host)"
        case .unknown: "—"
        }
    }

    /// For a build that only asks: what the last Test came to.
    var pill: String {
        switch check {
        case .none: "Not tested"
        case .asking: "Testing…"
        case .answered: "Answers"
        case .failed: "Not reachable"
        }
    }
    var detail: String {
        var version: String?
        if case .answered(_, let said) = check { version = said }
        return MachinePane.detail(label, version: version, reposDir: reposDir)
    }

    /// "It answers", "It answers · version 1.4.0", "It answers, with 2 problems".
    nonisolated static func answer(ok: Bool, version: String?, problems: Int) -> String {
        let head = ok ? "It answers" : problems == 0 ? "It answers, and can't work yet" : "It answers, with \(problems) problem\(problems == 1 ? "" : "s")"
        return version.map { head + " · version " + $0 } ?? head
    }
}

/// The machine, as a row: its mark, whether it answers, where it is, and what
/// the row's button does.
struct MachineCard<Trailing: View>: View {
    let pill: String
    let isLive: Bool
    let detail: String
    /// Why it isn't reachable, in its words.
    let why: String?
    /// Nothing to say of it yet: grey, not amber.
    var isQuiet = false
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        let ink = isLive ? InspectorInk.added : isQuiet ? Color.secondary : InspectorInk.approval
        SettingsCard {
            HStack(spacing: 12) {
                Image(systemName: "server.rack").font(.system(size: 15)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Harness").font(.system(size: 13, weight: .semibold))
                        Text(pill).font(.system(size: 11))
                            .padding(.horizontal, 8).padding(.vertical, 1)
                            .background(ink.opacity(0.14), in: Capsule()).foregroundStyle(ink)
                    }
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    if let why { Text(why).font(.system(size: 11)).foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

/// A confirmation that takes something away: y alone answers it, n or esc puts
/// it away, and ↩ does nothing. A held key and one pressed before the question
/// could be read answer nothing.
struct YesNoButtons: View {
    let verb: String
    var off: String? = nil
    /// Since when it is up; set by a test.
    var shown: Date? = nil
    let no: () -> Void
    let yes: () -> Void
    @State private var appeared = Date()

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let off { Text(off).font(.system(size: 11)).foregroundStyle(.secondary) }
            HStack(spacing: 6) {
                Spacer()
                Button(action: no) { HStack(spacing: 6) { Text("Cancel"); InspectorKeycap(keys: "n") } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
                Button(action: yes) { HStack(spacing: 6) { Text(verb); InspectorKeycap(keys: "y") } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, ink: InspectorInk.removed))
                    .disabled(off != nil)
            }
        }
        .padding(.top, 4)
        .background {
            YesNoKeys(since: shown ?? appeared, canSay: off == nil, no: no, yes: yes)
            // esc, as n.
            Button("", action: no).keyboardShortcut(.cancelAction).hidden().accessibilityHidden(true)
        }
        .onAppear { appeared = Date() }
    }
}

/// The y and n of a `YesNoButtons`, as the window gives them once nothing typed into took them.
private struct YesNoKeys: NSViewRepresentable {
    let since: Date
    let canSay: Bool
    let no: () -> Void
    let yes: () -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) {
        view.since = since; view.canSay = canSay; view.no = no; view.yes = yes
    }

    final class Catcher: NSView {
        var since = Date()
        var canSay = false
        var no: () -> Void = {}
        var yes: () -> Void = {}

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  let key = event.charactersIgnoringModifiers, key == "y" || key == "n" else { return super.performKeyEquivalent(with: event) }
            // Its own, answered or not: nothing under it hears a y.
            guard !event.isARepeat else { return true }
            if key == "n" { no() } else if canSay, InboxQueue.settled(since: since, now: Date()) { yes() }
            return true
        }
    }
}
