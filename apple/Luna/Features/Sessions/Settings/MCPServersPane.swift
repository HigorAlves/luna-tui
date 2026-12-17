import AppKit
import LunaDesign
import SwiftUI

/// Settings → AI Tools → MCP servers (Labs: Session tools; design: the "MCP servers in Settings" canvas): every server
/// the sessions Luna runs load, by engine and where it comes from, with what the last session said; Add (a preset or
/// your own) and Remove run the CLI's own command, shown first, from the click; a server can be switched off for Luna's
/// sessions only. Direct build only.
struct MCPServersPane: View {
    @Environment(AgentSessionStore.self) private var store
    @State private var desk = MCPServerDesk()
    @State private var engine: AgentKind = .claudeCode
    @State private var adding = false
    @State private var opened: MCPServers.Server?

    /// What the last Claude Code session said of its servers as it started.
    private var reported: [SessionDetails.Server] {
        store.sessions.filter { $0.kind == .claudeCode && $0.details != nil }
            .max { $0.lastActivity < $1.lastActivity }?.details?.servers ?? []
    }

    private var list: [MCPServers.Server] { desk.servers[engine] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("What the sessions Luna runs load: yours, a project's, a plugin's and Luna's own. Add and Remove run the CLI's own command, shown first, so your terminal gets the same servers.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Add server…") { adding = true }.buttonStyle(InspectorButtonStyle(tone: .primary))
            }
            Picker("Engine", selection: $engine) {
                Text("Claude Code").tag(AgentKind.claudeCode)
                Text("Codex").tag(AgentKind.codex)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            SettingsCard {
                if desk.isLoading && list.isEmpty {
                    note("Reading…")
                } else if list.isEmpty {
                    note(engine == .codex ? "Codex has no MCP server, or isn't installed." : "No MCP server yet. Add one.")
                } else {
                    ForEach(list) { row($0) }
                }
            }
            Text(engine == .claudeCode
                 ? "Status and tools are what the last session said as it started, never polled. A server switched off here is off for Luna's sessions only; your terminal still loads it."
                 : "A server switched off here is off for Luna's Codex threads only; your terminal still loads it.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem = desk.problem {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await desk.load(reported: reported) }
        .sheet(isPresented: $adding) {
            MCPAddSheet(engine: engine, desk: desk, reported: reported, close: { adding = false })
        }
        .sheet(item: $opened) { server in
            MCPServerSheet(server: server, desk: desk, reported: reported, close: { opened = nil })
        }
    }

    private func row(_ s: MCPServers.Server) -> some View {
        HStack(spacing: 12) {
            Button { opened = s } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text([s.transport.uppercased(), s.target].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Self.from(s)).font(.system(size: 11, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 5))
                    status(s.status).frame(width: 150, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if MCPServers.canSwitch(s) {
                Toggle(isOn: Binding(get: { !(desk.off[engine] ?? []).contains(s.name) }, set: { on in desk.setOff(s.name, engine, off: !on) })) { EmptyView() }
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .help("In Luna's sessions; your terminal is unchanged")
                    .accessibilityLabel("\(s.name) in Luna's sessions")
            } else {
                Text("Session tools").font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 74)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    @ViewBuilder private func status(_ s: MCPServers.Status) -> some View {
        switch s {
        case .connected(let tools): Label("Connected · \(tools)", systemImage: "circle.fill").font(.system(size: 11.5)).foregroundStyle(InspectorInk.added)
        case .needsSignIn: Label("Needs sign-in", systemImage: "circle.fill").font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval)
        case .failed(let why): Label(why, systemImage: "circle.fill").font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed)
        case .unknown: Text("Not seen yet").font(.system(size: 11.5)).foregroundStyle(.tertiary)
        }
    }

    nonisolated static func from(_ s: MCPServers.Server) -> String {
        switch s.source {
        case .user: "Yours · all projects"
        case .local(let folder): "Yours · " + URL(fileURLWithPath: folder).lastPathComponent
        case .projectFile: "Project's .mcp.json"
        case .plugin(let p): "Plugin · " + p
        case .luna: "Luna"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Add: a preset (Atlassian, GitHub) or your own, where it goes, and the exact command; nothing runs until Run and add.
struct MCPAddSheet: View {
    let engine: AgentKind
    let desk: MCPServerDesk
    let reported: [SessionDetails.Server]
    let close: () -> Void
    @State private var preset: String? = MCPServers.presets.first?.name
    @State private var name = ""
    @State private var isURL = true
    @State private var target = ""
    @State private var headerKey = ""
    @State private var headerValue = ""
    @State private var scope: MCPServers.Scope = .user
    @State private var refused: String?

    private var args: [String]? {
        if let p = MCPServers.presets.first(where: { $0.name == preset }) {
            return MCPServers.addArguments(engine, name: p.name, url: p.url, scope: scope)
        }
        let n = name.trimmingCharacters(in: .whitespaces), t = target.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !t.isEmpty, n.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        if isURL {
            let headers = headerKey.isEmpty ? [:] : [headerKey: headerValue]
            return MCPServers.addArguments(engine, name: n, url: t, headers: engine == .codex ? [:] : headers, scope: scope)
        }
        return MCPServers.addArguments(engine, name: n, command: t.split(separator: " ").map(String.init), scope: scope)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add an MCP server to \(engine.displayName)").font(.system(size: 15, weight: .bold))
            Picker("Kind", selection: Binding(get: { preset != nil }, set: { preset = $0 ? MCPServers.presets.first?.name : nil })) {
                Text("Presets").tag(true)
                Text("Your own").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200)
            if preset != nil {
                HStack(spacing: 10) {
                    ForEach(MCPServers.presets) { p in
                        Button { preset = p.name } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.title).font(.system(size: 13, weight: .semibold))
                                Text(p.blurb).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading).padding(12)
                            .background(preset == p.name ? SettingsTheme.accentWash : .clear, in: .rect(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(preset == p.name ? SettingsTheme.accent : Color.primary.opacity(0.12), lineWidth: preset == p.name ? 1.5 : 1))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow { Text("Name").font(.system(size: 12)); TextField("linear", text: $name).textFieldStyle(.roundedBorder) }
                    GridRow {
                        Text("Type").font(.system(size: 12))
                        Picker("Type", selection: $isURL) { Text("URL").tag(true); Text("Command").tag(false) }.pickerStyle(.segmented).labelsHidden().frame(width: 160)
                    }
                    GridRow { Text(isURL ? "URL" : "Command").font(.system(size: 12)); TextField(isURL ? "https://…/mcp" : "npx -y some-server", text: $target).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)) }
                    if isURL, engine == .claudeCode {
                        GridRow {
                            Text("Header").font(.system(size: 12))
                            HStack { TextField("X-Api-Key", text: $headerKey).textFieldStyle(.roundedBorder); TextField("Value", text: $headerValue).textFieldStyle(.roundedBorder) }
                        }
                    }
                }
                Label("A header or env value is written into \(engine.displayName)'s config in plain text. Prefer a server that signs you in by OAuth.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true)
            }
            if engine == .claudeCode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("WHERE IT GOES").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Picker("Where", selection: $scope) {
                        Text("All your projects").tag(MCPServers.Scope.user)
                        Text("This project, shared (.mcp.json)").tag(MCPServers.Scope.project)
                        Text("This project, only you").tag(MCPServers.Scope.local)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    if scope != .user {
                        Text("Run in your home folder: open the project's session to add it there instead.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("WHAT RUNS").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text(args.map { MCPServers.shown($0, tool: engine.tool) } ?? "Fill in a name and a \(isURL ? "URL" : "command").")
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(InspectorInk.terminalText)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(InspectorInk.terminal, in: .rect(cornerRadius: 8)).textSelection(.enabled)
                if preset == "atlassian" || preset == "github" {
                    Text("It signs you in by OAuth once it's added: Sign in on its row. Luna holds no token.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            if let refused { Text(refused).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", action: close).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(desk.running == nil ? "Run and add" : "Adding…") { add() }
                    .buttonStyle(InspectorButtonStyle(tone: args == nil ? .grey : .primary)).disabled(args == nil || desk.running != nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 600)
    }

    private func add() {
        guard let args else { return }
        refused = nil
        Task { if let why = await desk.perform(engine, args, reported: reported) { refused = why } else { close() } }
    }
}

/// One server: its status, Sign in, the switch for Luna's sessions, and Remove (yours or a project's, asked first).
struct MCPServerSheet: View {
    let server: MCPServers.Server
    let desk: MCPServerDesk
    let reported: [SessionDetails.Server]
    let close: () -> Void
    @State private var confirming = false
    @State private var said: String?

    var body: some View {
        let removal = MCPServers.removeArguments(server)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(server.name).font(.system(size: 15, weight: .bold))
                    Text([MCPServersPane.from(server), server.transport.uppercased(), server.target].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: close).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
            }
            if server.status == .needsSignIn || server.engine == .codex {
                VStack(alignment: .leading, spacing: 8) {
                    Text(server.engine == .codex
                         ? "Codex signs in to it with `codex mcp login`: a page opens in your browser."
                         : "Claude Code signs in to it in its /mcp: Terminal opens on it. Then every session has it.")
                        .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                    Button(server.engine == .codex ? "Sign in" : "Sign in in Terminal") {
                        Task { said = await desk.signIn(server, reported: reported) }
                    }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                }
            }
            if MCPServers.canSwitch(server) {
                Toggle("In Luna's sessions", isOn: Binding(get: { !(desk.off[server.engine] ?? []).contains(server.name) },
                                                          set: { on in desk.setOff(server.name, server.engine, off: !on) }))
                    .toggleStyle(.switch).font(.system(size: 12.5))
            }
            if let removal {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Remove from \(server.engine.displayName)").font(.system(size: 12.5))
                        Spacer()
                        Button("Remove…") { confirming = true }.buttonStyle(InspectorButtonStyle(tone: .grey, ink: InspectorInk.removed))
                    }
                    Text(MCPServers.shown(removal, tool: server.engine.tool)).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(InspectorInk.terminalText).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(InspectorInk.terminal, in: .rect(cornerRadius: 7)).textSelection(.enabled)
                }
            } else {
                Text(server.source == .luna ? "Luna's own: Settings → Labs → Session tools decides it."
                     : "A plugin's or a project's: it goes with its plugin (Settings → Mod) or its .mcp.json.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if let said { Text(said).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).textSelection(.enabled) }
        }
        .padding(22).frame(width: 520)
        .confirmationDialog("Remove \(server.name)?", isPresented: $confirming) {
            Button("Remove", role: .destructive) {
                guard let removal else { return }
                Task {
                    if let why = await desk.perform(server.engine, removal, cwd: MCPServers.folder(of: server), reported: reported) { said = why } else { close() }
                }
            }
        } message: {
            Text(removal.map { MCPServers.shown($0, tool: server.engine.tool) } ?? "")
        }
    }
}
