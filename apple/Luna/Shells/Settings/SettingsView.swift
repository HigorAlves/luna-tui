import SwiftUI
import LunaCore
import LunaDesign
import ServiceManagement
import AppKit

extension EnvironmentValues {
    // What Settings asks of services that are not observable: `Composition` hands each in.
    @Entry var assistantHasEngine: @MainActor () -> Bool = { false }
    @Entry var vercelConfigurationChanged: @MainActor () async -> Void = {}
    @Entry var keychainRead: @MainActor (String) -> String? = { _ in nil }
    @Entry var openOnboarding: @MainActor () -> Void = {}
}

/// Luna's Settings window: a sidebar of panes, the pane, and a toast that
/// says what was just saved or what went wrong.
struct SettingsView: View {
    @Environment(IslandState.self) private var state
    @Environment(SnapService.self) private var snapping
    @Environment(FeatureFlags.self) private var flags
    @Environment(IslandHotkey.self) private var islandHotkey
    @Environment(\.playSound) private var playSound
    @Environment(\.assistantHasEngine) private var assistantHasEngine
    @Environment(\.vercelConfigurationChanged) private var vercelConfigurationChanged
    @Environment(\.keychainRead) private var keychainRead
    @Environment(\.openOnboarding) private var openOnboarding
    #if !APPSTORE
    @Environment(MachineConnection.self) private var machine
    #endif
    @Environment(TeamsInbox.self) private var teams

    /// Bindings into the state and into snapping, as `@Bindable` makes them for a stored property.
    private var bound: Bindable<IslandState> { Bindable(state) }
    private var boundSnapping: Bindable<SnapService> { Bindable(snapping) }
    @State private var pane: SettingsPane = SettingsView.firstPane

    /// `-LunaSettingsPane buddy` opens Settings on a pane, in debug builds.
    private static var firstPane: SettingsPane {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "LunaSettingsPane"), let p = SettingsPane(rawValue: raw) { return p }
        #endif
        return .general
    }
    @State private var credentials = IntegrationCredentials.fromKeychain()
    /// What macOS says of Luna's login item, read back after every change
    /// and whenever Luna comes to the front (the user may approve it in
    /// System Settings meanwhile).
    @State private var loginItem = SMAppService.mainApp.status
    /// What the toast says; empty hides it. A leading ✓ or ❌ picks its glyph.
    @State private var notice = ""
    @State private var vercelProjects: [String] = []
    @State private var loadingVercel = false
    /// Taps on About's logo toward unlocking Labs.
    @State private var labsTaps = LabsUnlock()
    /// "3 more taps", under the version while the count is said.
    @State private var labsHint: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "Hide the buddy after", edited in minutes and kept in seconds; one minute at least.
    private var minutesAway: Binding<Double> {
        Binding(get: { state.absenceInterval / 60 }, set: { state.absenceInterval = 60 * max(1, $0) })
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            detail
        }
        .frame(width: 780, height: 720)
        .background(SettingsTheme.page)
        // Every stock control (pickers, sliders, links) in the buddy's accent.
        .tint(SettingsTheme.accent)
        .onChange(of: pane) { notice = "" }
        // The island can ask for a pane: an integration's "Set up…", say.
        .onAppear(perform: takeRequestedPane)
        .onChange(of: state.requestedSettingsPane) { takeRequestedPane() }
        // The Harness dropping while one of its panes is open: Settings → Harness, which says why, never a pane the
        // sidebar no longer lists.
        .onChange(of: machineGroup) { _, group in
            if !pane.isShown(labsUnlocked: flags.labsUnlocked, isOn: { flags.isOn($0) }, machine: group) { pane = pane.routed(machine: group) }
        }
    }

    /// The Machine group's state: from the connection, or in the App Store build the token kept.
    private var machineGroup: MachineGroupState { MachinePanes.groupState }

    private func takeRequestedPane() {
        guard let requested = state.requestedSettingsPane else { return }
        state.requestedSettingsPane = nil
        // A pane its flag hides is never opened, even when the island asks.
        let routed = requested.routed(machine: machineGroup)
        guard routed.isShown(labsUnlocked: flags.labsUnlocked, isOn: { flags.isOn($0) }, machine: machineGroup) else { return }
        pane = routed
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.Group.allCases, id: \.self) { group in
                    let rows = group.visiblePanes(labsUnlocked: flags.labsUnlocked, isOn: { flags.isOn($0) }, machine: machineGroup)
                    if let title = group.title, !rows.isEmpty {
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 10)
                            .padding(.top, 12)
                            .padding(.bottom, 3)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(rows) { sidebarItem($0) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 46)   // clears the traffic lights
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .frame(width: 224)
        .background(
            LinearGradient(colors: [SettingsTheme.sidebarTop, SettingsTheme.sidebarBottom],
                           startPoint: .top, endPoint: .bottom),
            in: .rect(cornerRadius: 18, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(SettingsTheme.sidebarStroke))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .padding(8)
    }

    private func sidebarItem(_ item: SettingsPane) -> some View {
        let selected = pane == item
        return Button { pane = item } label: {
            HStack(spacing: 10) {
                if let brand = item.brand {
                    BrandTile(glyph: brand.glyph, colorHex: brand.colorHex, size: 22)
                } else {
                    SettingsIconTile(symbol: item.symbol, tint: item.tint, size: 22)
                }
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if isConfigured(item) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                        .accessibilityLabel("Configured")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? SettingsTheme.selection : .clear,
                        in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func isConfigured(_ item: SettingsPane) -> Bool {
        switch item {
        case .mod:       !state.claudeSessions.isEmpty
        case .assistant: assistantHasEngine()
        case .vercel:    !credentials.vercelToken.isEmpty
        #if !APPSTORE
        case .machine:   machine.status == .live
        #endif
        case .teams:     teams.state == .connected
        default:         false
        }
    }

    // MARK: - Detail

    private var detail: some View { scrollingDetail }

    private var paneTitle: some View {
        Text(pane.title)
            .font(.system(size: 22, weight: .bold))
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private var scrollingDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                paneTitle
                paneContent
            }
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 64)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(pane)   // every pane opens scrolled to the top
        .overlay(alignment: .bottom) { statusToast }
    }

    @ViewBuilder
    private var paneContent: some View {
        switch pane {
        case .general:   generalPane
        case .buddy: BuddySettingsPane(state: state, flash: flash)
        case .writing:   WritingPane(state: state, flash: flash)
        case .focus:     focusPane
        case .snapping:  SnappingPane(service: snapping)
        case .mod:       ModSettingsPane(state: state, flash: flash)
        case .agents:    AgentsPane(flash: flash)
        case .sessions:  SessionsSettingsPane(state: state, flash: flash)
        case .mcp:
            #if APPSTORE
            EmptyView()
            #else
            MCPServersPane()
            #endif
        case .assistant: AssistantPane(state: state, flash: flash)
        case .usage:     usagePane
        case .island:
            IslandPane(state: state,
                            isConfigured: { isConfigured(SettingsPane(integration: $0)) },
                            open: { pane = $0 })
        case .about:     aboutPane
        case .labs:      LabsPane(onHide: { pane = .about })
        case .vercel:
            integrationPane(pane)
        case .machine:
            MachinePane(flash: flash)
        case .teams:
            TeamsSettingsPane(flash: flash)
        case .machineGitHub, .machineJira, .machineSlack, .projects, .machineTickets, .machineInbox, .budgets, .storage:
            MachineGroupPane(pane: pane, state: machineGroup, flash: flash, open: { pane = $0 })
        }
    }

    // MARK: - General

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                SettingsToggleRow(title: "Launch at login", symbol: "power", subtitle: LoginItemStatus.note(loginItem),
                                  isOn: Binding(get: { LoginItemStatus.isOn(loginItem) }, set: { openAtLogin($0) }))
                if loginItem == .requiresApproval {
                    SettingsRow(title: "Approve Luna in Login Items", symbol: "checkmark.shield") {
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                    }
                }
            }
            .onAppear { loginItem = SMAppService.mainApp.status }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                loginItem = SMAppService.mainApp.status
            }
            SettingsFootnote(text: "Luna lives in the menu bar and the notch. It shows in the Dock only while one of its windows is open.")

            AppIconPicker(selection: bound.appIcon)
                .padding(.top, 14)

            #if !APPSTORE
            if flags.isOn(.onboarding) {
                SettingsCard {
                    SettingsRow(title: "Set up Luna", symbol: "wand.and.stars",
                                subtitle: "The first-run walk-through: your buddy, your agents and permissions.") {
                        Button("Open") { openOnboarding() }.controlSize(.small)
                    }
                }
                .padding(.top, 14)
            }
            #endif

            SettingsSectionHeader(title: "Behaviour", symbol: "moon.zzz")
                .padding(.top, 14)
            SettingsCard {
                SettingsRow(title: "Close the island after", symbol: "rectangle.compress.vertical") {
                    numberField(bound.autoCloseInterval, unit: "seconds idle")
                }
                SettingsRow(title: "Hide the buddy after", symbol: "eye.slash") {
                    numberField(minutesAway, unit: "minutes away")
                }
            }
            SettingsFootnote(text: "0 seconds is Off: the island stays open until you press Esc or close it. Your buddy sleeps when you step away, and wakes when the pointer moves.")

            SettingsSectionHeader(title: "Sound", symbol: "speaker.wave.2")
                .padding(.top, 14)
            SettingsCard {
                SettingsToggleRow(title: "Play sounds", symbol: "speaker.wave.2", isOn: bound.soundEnabled)
                SettingsToggleRow(title: "Stay quiet while the terminal is focused", symbol: "terminal",
                                  isOn: bound.muteWhenTerminalFocused)
                    .disabled(!state.soundEnabled)
                SettingsRow(title: "Volume", symbol: "speaker.wave.1") {
                    HStack(spacing: 10) {
                        // Let go of the slider and the buddy chirps at the new volume.
                        Slider(value: bound.soundVolume, in: 0...0.2) { editing in
                            if !editing { playSound("blip") }
                        }
                            .tint(SettingsTheme.accent)
                            .frame(width: 180)
                        // The slider tops out at 0.2, which the label calls 100 %.
                        Text(state.soundVolume / 0.2, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .disabled(!state.soundEnabled)
                }
            }
            SettingsFootnote(text: "Your buddy chirps when Claude Code needs you, finishes, or hits an error.")

            SettingsSectionHeader(title: "Shortcut", symbol: "keyboard")
                .padding(.top, 14)
            SettingsCard {
                SettingsToggleRow(title: "Open the island with a shortcut", symbol: "keyboard",
                                  isOn: bound.hotkeyEnabled)
                if state.hotkeyEnabled {
                    SettingsRow(title: "Shortcut", symbol: "command") {
                        ShortcutRecorderButton(flags: bound.hotkeyFlags, code: bound.hotkeyCode)
                    }
                }
            }
            SettingsFootnote(text: islandHotkey.status == .taken
                ? "⚠️ Another shortcut already uses this combination — a Snapping command, macOS, or another app. Pick a different one."
                : "Click the shortcut, then press a new combination. It must include at least one modifier.")

            ICloudSection(isOn: bound.iCloudSync)

            #if !APPSTORE
            UpdatesSection()
            #endif
        }
    }

    private func numberField(_ value: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 6) {
            TextField(unit, value: value, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(width: 56)
            Text(unit)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
        }
    }

    // MARK: - Focus Timer

    private var focusPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                SettingsRow(title: "Focus", symbol: "brain.head.profile") {
                    numberField(bound.pomodoroConfig.focusMinutes, unit: "minutes")
                }
                SettingsRow(title: "Short break", symbol: "cup.and.saucer") {
                    numberField(bound.pomodoroConfig.shortBreakMinutes, unit: "minutes")
                }
                SettingsRow(title: "Long break", symbol: "sofa") {
                    numberField(bound.pomodoroConfig.longBreakMinutes, unit: "minutes")
                }
                SettingsRow(title: "Long break after", symbol: "repeat") {
                    HStack(spacing: 6) {
                        Stepper(value: bound.pomodoroConfig.sessionsBeforeLongBreak, in: 2...8) {
                            Text("\(state.pomodoroConfig.sessionsBeforeLongBreak)")
                                .monospacedDigit()
                                .frame(width: 18, alignment: .trailing)
                        }
                        Text("sessions")
                            .foregroundStyle(.secondary)
                            .frame(width: 96, alignment: .leading)
                    }
                }
                SettingsRow(title: "Daily goal", symbol: "target") {
                    HStack(spacing: 6) {
                        Stepper(value: bound.pomodoroConfig.dailyGoalMinutes, in: 0...600, step: 15) {
                            Text(state.pomodoroConfig.dailyGoalMinutes == 0 ? "None" : FocusWords.length(seconds: Double(state.pomodoroConfig.dailyGoalMinutes) * 60))
                                .monospacedDigit()
                                .frame(width: 64, alignment: .trailing)
                        }
                        Text("a day")
                            .foregroundStyle(.secondary)
                            .frame(width: 96, alignment: .leading)
                    }
                }
            }
            SettingsFootnote(text: "A running focus shows in a bubble beside the notch. The break starts when you press ↩, and the next focus never starts by itself. Plan my day fits focus blocks around your meetings to meet the daily goal.")

            FocusRulesSection(rules: bound.focusRules)

            FocusDeskSection(deskID: boundSnapping.focusDeskID, hidden: boundSnapping.hideWhileFocusing,
                             desks: snapping.desks?.desks ?? [])
        }
    }

    // MARK: - Claude Code

    private var usagePane: some View { UsagePane() }

    // MARK: - Integrations

    private func integrationPane(_ item: SettingsPane) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let id = item.integrationId {
                SettingsCard {
                    SettingsToggleRow(title: "Follow on Home", symbol: "list.bullet.rectangle",
                                      subtitle: "Up next mentions \(item.title) when it has news.",
                                      isOn: Binding(get: { state.activeIntegrations.contains(id) },
                                                    set: { _ in state.toggleIntegration(id) }))
                }
            }

            SettingsSectionHeader(title: "Credentials", symbol: "key")
                .padding(.top, 14)
            SettingsCard {
                credentialRows(item)
            }
            HStack(alignment: .top) {
                SettingsFootnote(text: "Stored in your Keychain. Luna only contacts the services you configure.")
                Spacer()
                SettingsAccentButton("Save") { saveIntegrations() }
            }
        }
    }

    @ViewBuilder
    private func credentialRows(_ item: SettingsPane) -> some View {
        switch item {
        case .vercel:
            SecretField(title: "Token", placeholder: "Vercel token", text: $credentials.vercelToken, onCommit: saveIntegrations)
            IntegrationFilterRow(label: "Projects", items: vercelProjects, filter: bound.vercelProjectFilter,
                                 loading: loadingVercel, onLoad: loadVercelProjects)
        default:
            EmptyView()
        }
    }

    // MARK: - About

    private var aboutPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                // The chosen mark; NSApp's icon isn't observable, so a new pick would not redraw it.
                Image(nsImage: AppIcons.image(for: state.appIcon) ?? NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    // Ten taps unlock Labs; nothing says so until the last three.
                    .contentShape(.rect)
                    .onTapGesture(perform: tapLogo)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Luna").font(.system(size: 17, weight: .semibold))
                    Text("Version \(AppVersion.current.label)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let labsHint {
                        Text(labsHint)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.pop(reduceMotion), value: labsHint)
            }
            .padding(.bottom, 6)

            SettingsCard {
                ForEach(AppLinks.about, id: \.title) { link in
                    aboutLink(link.title, symbol: link.symbol, url: link.url)
                }
            }
            SettingsFootnote(text: "Luna has no telemetry. It only talks to the services you configure.")
        }
    }

    /// One tap on About's logo. The tenth in a row unlocks Labs and opens it.
    private func tapLogo() {
        guard !flags.labsUnlocked else { return }
        switch labsTaps.tap(at: .now) {
        case .counting:
            labsHint = nil
        case .remaining(let left):
            let hint = left == 1 ? "1 more tap" : "\(left) more taps"
            labsHint = hint
            // A pause starts the count over, so the hint goes with it.
            Task {
                try? await Task.sleep(for: .seconds(LabsUnlock.window))
                if labsHint == hint { labsHint = nil }
            }
        case .unlocked:
            labsHint = nil
            flags.unlockLabs()
            pane = .labs
            flash("\u{2713} Labs unlocked, under System")
        }
    }

    private func aboutLink(_ title: String, symbol: String, url: URL) -> some View {
        SettingsRow(title: title, symbol: symbol) {
            Link(destination: url) {
                Image(systemName: "arrow.up.right.square")
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("Open \(title)")
        }
    }

    // MARK: - Shared

    private var statusToast: some View {
        ZStack {
            if !notice.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .red : .green)
                    Text(displayedStatus)
                        .font(.system(size: 12))
                        .lineLimit(2)
                    Button {
                        notice = ""
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: .capsule)
                .overlay(Capsule().strokeBorder(SettingsTheme.cardStroke))
                .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
                .padding(.bottom, 16)
                .padding(.horizontal, 28)
                // Rises from the bottom edge; under Reduce Motion it fades.
                .transition(reduceMotion ? AnyTransition.opacity
                            : AnyTransition.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // The transition had no animation to run in: the message is set by
        // plain assignments all over this view, so the toast popped in and
        // out. Attached here, outside the condition, every one of them moves it.
        .animation(Motion.pop(reduceMotion), value: notice.isEmpty)
    }

    /// The status text without the "✓ " / "❌ " prefix the actions add, since
    /// the toast already shows a glyph.
    private var displayedStatus: String {
        var text = notice
        for prefix in ["\u{274C} ", "\u{2713} "] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        return text
    }

    private var isError: Bool {
        notice.hasPrefix("\u{274C}") || notice.lowercased().hasPrefix("error")
    }

    /// Shows a confirmation and clears it, so settings don't accumulate stale
    /// success messages the way the old single status line did.
    private func flash(_ message: String) {
        notice = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == message { notice = "" }
        }
    }


    // MARK: - Saving and loading

    /// The switch's one write. What it shows next is what macOS reports, not
    /// what was asked: a refusal or a pending approval leaves it off, with no
    /// second call to undo the first.
    private func openAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        do {
            try on ? service.register() : service.unregister()
        } catch {
            notice = "❌ Startup: \(error.localizedDescription)"
        }
        loginItem = service.status
    }

    private func saveIntegrations() {
        credentials.save()
        notice = "✓ Integration keys saved."
        // A poller with no key rests until it is told there may be one.
        Task { await vercelConfigurationChanged() }
    }

    private func loadVercelProjects() {
        guard let token = keychainRead(Integration.vercelTokenItem) else {
            notice = "❌ Save Vercel token first."
            return
        }
        loadingVercel = true
        Task {
            vercelProjects = await VercelSource.projectNames(token: token)
            loadingVercel = false
            if vercelProjects.isEmpty { notice = "❌ No Vercel projects found." }
        }
    }
}

/// What Settings → General says of Launch at login, from what macOS reports.
enum LoginItemStatus {
    /// On only once macOS runs it at login; waiting for approval, it doesn't yet.
    nonisolated static func isOn(_ status: SMAppService.Status) -> Bool { status == .enabled }

    nonisolated static func note(_ status: SMAppService.Status) -> String? {
        status == .requiresApproval
            ? "Waiting for your approval in System Settings → General → Login Items."
            : nil
    }
}

/// The integration keys while Settings edits them. Read from the Keychain when
/// Settings opens and written back on Save; a field left empty removes its item.
struct IntegrationCredentials: Equatable {
    var vercelToken = ""

    /// Each field and the Keychain item it lives in.
    static var items: [(field: WritableKeyPath<Self, String>, key: String)] {
        [(\.vercelToken, Integration.vercelTokenItem)]
    }

    static func fromKeychain(_ keychain: KeychainStore = .shared) -> Self {
        items.reduce(into: Self()) { credentials, item in credentials[keyPath: item.field] = keychain.get(item.key) ?? "" }
    }

    func save(to keychain: KeychainStore = .shared) {
        for item in Self.items {
            let value = self[keyPath: item.field]
            if value.isEmpty { keychain.remove(item.key) } else { keychain.set(item.key, value: value) }
        }
    }
}

// MARK: - Integration filter row (Vercel projects)

/// Which of a list to follow. An empty filter means all of them, so a new
/// project is followed without anyone having to tick it.
struct IntegrationFilterRow: View {
    let label: String
    let items: [String]
    @Binding var filter: Set<String>
    let loading: Bool
    let onLoad: () -> Void

    /// The filter once `item` is ticked or unticked. Unticking one while all
    /// are followed lists the others; ticking the last one back is "all" again.
    static func filter(_ filter: Set<String>, setting item: String, to on: Bool, among all: [String]) -> Set<String> {
        var picked = filter.isEmpty ? Set(all) : filter
        if on { picked.insert(item) } else { picked.remove(item) }
        return picked == Set(all) ? [] : picked
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label).font(.system(size: 13))
                Spacer()
                Group {
                    if loading { ProgressView() } else { Button(items.isEmpty ? "Load list" : "Refresh", action: onLoad) }
                    if !filter.isEmpty { Button("Clear") { filter = [] } }
                }
                .controlSize(.small)
            }
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(items, id: \.self) { item in
                        Toggle(item, isOn: Binding(
                            get: { filter.isEmpty || filter.contains(item) },
                            set: { filter = Self.filter(filter, setting: item, to: $0, among: items) }))
                        .font(.system(size: 12))
                        .toggleStyle(.checkbox)
                        .tint(SettingsTheme.accent)
                    }
                }
                .padding(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 8))
                .glassEffect(.regular, in: .rect(cornerRadius: 8))
                Text(filter.isEmpty ? "Watching all \(items.count)" : "Watching \(filter.count) of \(items.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - The island's shortcut

/// Shows the shortcut as dark keycaps; click it, then press a new combination.
struct ShortcutRecorderButton: View {
    @Binding var flags: UInt
    @Binding var code: UInt16
    @State private var isRecording = false
    @State private var capture = KeyCapture()

    var body: some View {
        Button(action: record) {
            HStack(spacing: 4) {
                if isRecording {
                    Text("Press keys…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(SettingsTheme.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(SettingsTheme.accent, lineWidth: 1.5))
                } else {
                    ForEach(keys.indices, id: \.self) { Keycap(label: keys[$0]) }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Recording shortcut" : "Shortcut \(keys.joined())")
        .accessibilityHint("Click, then press a new key combination")
        // Left mid-recording (another pane, the window closed): stop listening.
        .onDisappear {
            guard isRecording else { return }
            capture.stop()
            isRecording = false
        }
    }

    private func record() {
        guard !isRecording else { return }
        isRecording = true
        // While it listens every global shortcut is held (`KeyCapture`), else
        // pressing the current one again opens the island instead.
        capture.start { combo in
            if let combo {
                flags = combo.modifiers.rawValue
                code = combo.keyCode
            }
            isRecording = false
        }
    }

    /// One cap a modifier, in the order macOS menus write them, then the key.
    private var keys: [String] {
        let held = NSEvent.ModifierFlags(rawValue: flags)
        let modifiers: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return modifiers.filter { held.contains($0.0) }.map(\.1) + [KeyboardShortcut.keyName(code)]
    }
}

/// One dark keyboard key.
private struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(.white)
            .frame(minWidth: 28, minHeight: 28)
            .padding(.horizontal, label.count > 1 ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.12)],
                                         startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            )
    }
}

// MARK: - Secret field

/// A Keychain-backed credential row: label, masked value, and a reveal toggle.
///
/// Reveal matters more than it looks — these are pasted keys, and without a way
/// to see them a mistyped character is invisible until an integration silently
/// fails to poll.
struct SecretField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var onCommit: (() -> Void)? = nil
    /// Also commits when the field loses focus with a changed value, not only on Return.
    var commitsOnBlur = false

    @State private var isRevealed = false
    @State private var committed: String?
    @FocusState private var focused: Bool

    var body: some View {
        SettingsRow(title: title) {
            HStack(spacing: 6) {
                Group {
                    if isRevealed {
                        TextField(placeholder, text: $text)
                    } else {
                        SecureField(placeholder, text: $text)
                    }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .focused($focused)
                .accessibilityLabel(title)
                .onSubmit(commit)
                .onAppear { if committed == nil { committed = text } }
                .onChange(of: focused) { _, now in if !now, commitsOnBlur, text != committed { commit() } }

                Button {
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                }
                .buttonStyle(.plain)
                .help(isRevealed ? "Hide" : "Reveal")
                .accessibilityLabel(isRevealed ? "Hide \(title)" : "Reveal \(title)")
            }
        }
    }

    private func commit() {
        committed = text
        onCommit?()
    }
}

