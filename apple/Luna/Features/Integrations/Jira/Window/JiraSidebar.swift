import SwiftUI
import LunaDesign
import BuddyEngine

/// Jira's sidebar, as the study draws it: "Key or text" (a key jumps to its
/// issue), the Views with their counts (New from intake's in the accent),
/// each set-up project by its Jira key, the token's last days, and each site
/// with when the machine last read it at the foot.
struct JiraSidebar: View {
    @Environment(IslandState.self) private var island
    /// Bumped by `/` in the list: the search takes the cursor.
    var searchAsks = 0
    @Environment(JiraWindow.self) private var window
    @Environment(JiraStore.self) private var jira
    @Environment(BoardStore.self) private var boardStore

    var body: some View {
        @Bindable var window = window
        let board = boardStore.board
        let counts = JiraInbox.counts(window.inputs(board: board), now: Date(), timeZone: window.timeZone)
        let takesIn = board.projects.contains { p in
            let s = jira.settings(for: p.id)
            return !p.archived && s.isLinked && s.takesIn
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                // With no machine the list beside says "Connect a Harness"; this column only says what a machine without a site lacks.
                if !jira.hasMachine() {
                    EmptyView()
                } else if !jira.isSetUp {
                    Text("Add a site in Settings → Integrations → Jira: your issues show here.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.top, 10)
                } else {
                header("Views")
                ForEach(JiraView.sidebar, id: \.self) { v in
                    // New from intake shows once an intake is set up and read.
                    if v != .intake || (takesIn && window.intakeRead) {
                        row(v, count: counts[v] ?? 0)
                    }
                }
                let projects = window.projects(board: board)
                if !projects.isEmpty {
                    if !(jira.machineReads?.mixes ?? false) { header("Projects") }
                    machineProjects(projects)
                }
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 6)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                SidebarSearchField(text: $window.query, prompt: jira.machineReads?.mixes == true ? "Key or text, every site" : "Key or text: PLAT-123", keycap: "/", focusAsk: searchAsks)
                    .onSubmit { window.submit() }
                if window.looking {
                    Text("Reading \(JiraInbox.key(in: window.query) ?? "the issue")…")
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 8)
                } else if let why = window.lookFailure {
                    Text(why).font(.system(size: 11)).foregroundStyle(InspectorInk.removed)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if jira.hasMachine(), jira.isSetUp { machineFoot }
            }
            .padding(.bottom, 12)
        }
    }

    private func row(_ v: JiraView, count: Int) -> some View {
        let on = window.view == v
        let accent = v == .intake
        return ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { pick(v) }) {
            HStack(spacing: 8) {
                Image(systemName: v.symbol).font(.system(size: 13)).frame(width: 16)
                    .foregroundStyle(on ? SettingsTheme.onAccent : Color.primary)
                Text(v.label).font(.system(size: 13, weight: on ? .semibold : .regular))
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: accent && !on ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(on ? SidebarRowStyle.subtitle(selected: true)
                                         : accent ? SettingsTheme.accent : SidebarRowStyle.subtitle(selected: false))
                }
            }
        }
    }

    /// Each site's projects under its address, where sites meet.
    @ViewBuilder private func machineProjects(_ projects: [JiraWindowProject]) -> some View {
        let sites = jira.machineReads?.sites.map(\.site) ?? []
        if sites.count > 1 {
            ForEach(sites, id: \.self) { site in
                let here = projects.filter { $0.site == site }
                if !here.isEmpty {
                    HStack(spacing: 6) {
                        header(JiraMachineWords.tag(site, among: sites))
                        Spacer(minLength: 4)
                        Text(site).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .padding(.trailing, 10).padding(.top, 10)
                    }
                    ForEach(here) { p in projectRow(key: p.key, name: p.name, boardProject: p.project, site: site) }
                }
            }
        } else {
            ForEach(projects) { p in projectRow(key: p.key, name: p.name, boardProject: p.project, site: p.site) }
        }
    }

    /// Each site and when it was read; a token's last days, and what can't be read, in amber.
    @ViewBuilder private var machineFoot: some View {
        let reads = jira.machineReads
        let sites = reads?.sites ?? [], names = sites.map(\.site)
        ForEach(sites) { site in
            if let warning = JiraWords.expiryWarning(site.tokenExpires, now: Date()) {
                tokenCard(sites.count > 1 ? warning.replacingOccurrences(of: "The API token", with: "\(JiraMachineWords.tag(site.site, among: names))'s token") : warning)
            }
        }
        Button { Task { await window.refresh() } } label: {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(sites) { site in
                    HStack(spacing: 6) {
                        Circle().fill(site.problem == nil && window.offline == nil ? Color(hex: BotState.finished.hex) : Color(hex: BotState.approval.hex)).frame(width: 7, height: 7)
                        Text(JiraMachineWords.tag(site.site, among: names) + " · "
                             + (jira.reading ? "reading…" : window.offline != nil ? "not reached" : site.problem == nil ? JiraWords.readAgo(site.readAt ?? jira.lastRead, now: Date()) : "can't be read"))
                            .lineLimit(1)
                    }
                }
                if sites.isEmpty { Text(window.offline == nil ? "Harness · no Jira site" : "The Harness can't be reached").lineLimit(1) }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Read by the Harness; click to read them again")
        .disabled(jira.reading || window.refreshing)
    }

    private func projectRow(key: String, name: String, boardProject: String, site: String? = nil) -> some View {
        let on = window.view == .project(key, site: site)
        return ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { pick(.project(key, site: site)) }) {
            HStack(spacing: 8) {
                Text(key).font(.system(size: 11, weight: .bold, design: .monospaced)).lineLimit(1)
                    .foregroundStyle(on ? SettingsTheme.onAccent : GitInk.strong)
                    .frame(minWidth: 34, alignment: .leading).fixedSize()
                Text(name).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 4)
                Text(boardProject).font(.system(size: 11)).lineLimit(1).foregroundStyle(SidebarRowStyle.subtitle(selected: on))
            }
        }
        .help("\(key) in Jira, set up for the board's \(boardProject)")
    }

    /// "The API token expires in 11 days. Renew": one paragraph, Renew a
    /// link in it that opens Settings → Integrations → Jira.
    private func tokenCard(_ warning: String) -> some View {
        Text(Self.tokenLine(warning))
            .foregroundStyle(JiraInk.amberText)
            .tint(SettingsTheme.accent)
            .environment(\.openURL, OpenURLAction { url in
                guard url == Self.renew else { return .systemAction }
                island.openSettings(at: .machineJira)
                return .handled
            })
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("Settings → Integrations → Jira: replace the token")
        .font(.system(size: 11.5))
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(JiraInk.amberWash, in: .rect(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 12)
    }

    /// Where Renew points: handled in the window, never opened.
    nonisolated static let renew = URL(string: "luna-jira:renew")!

    /// "The API token expires in 11 days. Renew", Renew the link.
    nonisolated static func tokenLine(_ warning: String) -> AttributedString {
        var text = AttributedString(warning + ". ")
        var link = AttributedString("Renew")
        link.link = renew
        text += link
        return text
    }

    private func pick(_ v: JiraView) {
        window.view = v
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}
