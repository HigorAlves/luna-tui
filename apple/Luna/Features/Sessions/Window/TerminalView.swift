import SwiftUI
import AppKit
import LunaRuntime
import LunaDesign

/// One session's terminal view (Labs: Session tools, direct build): the
/// agent's own TUI on a PTY of its own, drawn as a grid of text. Redrawn when
/// output arrives, coalesced to one draw per beat, never on a timer.
@MainActor
@Observable
final class TerminalViewModel {
    let sessionId: UUID
    private(set) var screen = TerminalScreen()
    private(set) var ended = false
    private(set) var problem: String?
    @ObservationIgnored private var pty: PTYProcess?
    @ObservationIgnored private var pending = Data()
    @ObservationIgnored private var flushing = false
    /// The transcript and how long it was as the view opened: what was added is read back on close.
    @ObservationIgnored private var transcript: (url: URL, offset: UInt64, kind: AgentKind)?
    /// One draw per beat at most, as output comes.
    static let beat: Duration = .milliseconds(33)

    init(sessionId: UUID) { self.sessionId = sessionId }

    /// Starts the CLI's resume on the PTY; nothing in the test host.
    func start(_ session: AgentSession, cols: Int, rows: Int) async {
        #if !APPSTORE
        guard !HookServer.isTestHost, let command = TerminalSession.command(session) else { return }
        let found = await LoginShell.locate(command.tool, fallbacks: ["/opt/homebrew/bin/\(command.tool)", "/usr/local/bin/\(command.tool)"])
        guard let url = found.url else { problem = "\(command.tool) isn't installed."; ended = true; return }
        let env = TerminalSession.environment(base: ProcessInfo.processInfo.environment, path: found.path, kind: session.kind)
        transcript = Self.transcript(for: session)
        screen.resize(cols: cols, rows: rows)
        let pty = PTYProcess()
        do {
            try pty.start(executable: url.path, arguments: command.arguments, cwd: session.cwd, environment: env, cols: cols, rows: rows)
        } catch {
            problem = error.localizedDescription; ended = true; return
        }
        self.pty = pty
        for await chunk in pty.output { take(chunk) }
        flush()
        ended = true
        #endif
    }

    private func take(_ chunk: Data) {
        pending.append(chunk)
        guard !flushing else { return }
        flushing = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.beat)
            self?.flush()
        }
    }

    private func flush() {
        flushing = false
        guard !pending.isEmpty else { return }
        screen.feed(pending)
        pending = Data()
    }

    func type(_ data: Data) { pty?.write(data) }

    func resize(cols: Int, rows: Int) {
        guard cols != screen.cols || rows != screen.rows else { return }
        screen.resize(cols: cols, rows: rows)
        pty?.resize(cols: cols, rows: rows)
    }

    /// Hangs up, waits for the CLI to end, and returns what its transcript gained meanwhile.
    func close() async -> [AgentMessage] {
        pty?.terminate()
        for _ in 0..<40 where !(pty?.status != nil || ended) { try? await Task.sleep(for: .milliseconds(50)) }
        guard let transcript, let handle = try? FileHandle(forReadingFrom: transcript.url) else { return [] }
        defer { try? handle.close() }
        try? handle.seek(toOffset: transcript.offset)
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        return transcript.kind == .codex ? TerminalSession.tail(codex: text) : TerminalSession.tail(claude: text)
    }

    /// The session's transcript file and its length now: Claude Code's under
    /// ~/.claude/projects, Codex's rollout under ~/.codex/sessions. Read only.
    private static func transcript(for s: AgentSession) -> (url: URL, offset: UInt64, kind: AgentKind)? {
        guard let id = s.agentSessionId else { return nil }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var found: URL?
        if s.kind == .claudeCode {
            let projects = home.appendingPathComponent(".claude/projects")
            for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
                let file = dir.appendingPathComponent("\(id).jsonl")
                if fm.fileExists(atPath: file.path) { found = file; break }
            }
        } else if s.kind == .codex {
            let sessions = home.appendingPathComponent(".codex/sessions")
            let walk = fm.enumerator(at: sessions, includingPropertiesForKeys: nil)
            while let url = walk?.nextObject() as? URL {
                if url.lastPathComponent.hasSuffix("\(id).jsonl") { found = url; break }
            }
        }
        guard let found, let size = (try? fm.attributesOfItem(atPath: found.path))?[.size] as? NSNumber else { return nil }
        return (found, size.uint64Value, s.kind)
    }
}

/// The open terminal views, by session.
@MainActor
@Observable
final class TerminalViews {
    static let shared = TerminalViews()
    private(set) var open: [UUID: TerminalViewModel] = [:]

    /// Opens it, when the session can be: its transport is put to rest and its composer refuses meanwhile.
    func open(_ session: AgentSession, store: AgentSessionStore = .shared) -> String? {
        if let why = TerminalSession.refusal(session) { return why }
        guard store.openTerminal(session.id) else { return TerminalSession.closeFirst }
        open[session.id] = TerminalViewModel(sessionId: session.id)
        return nil
    }

    /// Closes it: the CLI is hung up on and what it said comes back into the thread.
    func close(_ id: UUID, store: AgentSessionStore = .shared) {
        guard let model = open.removeValue(forKey: id) else { return }
        Task { @MainActor in store.closeTerminal(id, tail: await model.close()) }
    }
}

struct TerminalView: View {
    let session: AgentSession
    let model: TerminalViewModel
    var onClose: () -> Void

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    nonisolated static let cell = CGSize(width: 7.23, height: 15)

    nonisolated static func size(for area: CGSize) -> (cols: Int, rows: Int) {
        (max(20, Int((area.width - 24) / cell.width)), max(5, Int((area.height - 16) / cell.height)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "apple.terminal")
                Text(TerminalSession.command(session).map { "\($0.tool) \($0.arguments.joined(separator: " "))" } ?? "Terminal")
                    .font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                if model.ended { Text("ended").font(.system(size: 11)).foregroundStyle(.secondary) }
                Spacer()
                Button("Close terminal", systemImage: "xmark.circle", action: onClose)
                    .help("Hang up the CLI; what it said comes back into the thread, and the composer works again")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14).frame(height: 32)
            .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            if let problem = model.problem {
                ContentUnavailableView(problem, systemImage: "exclamationmark.triangle")
            } else {
                GeometryReader { g in
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                let lines = model.screen.lines
                                ForEach(lines.indices, id: \.self) { i in
                                    Text(Self.attributed(lines[i])).frame(height: Self.cell.height, alignment: .leading).id(i)
                                }
                            }
                            .font(Font(Self.font))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .textSelection(.enabled)
                        }
                        .onChange(of: model.screen.lines.count) { _, n in scroll.scrollTo(n - 1, anchor: .bottom) }
                    }
                    .background(TerminalKeyCatcher { model.type($0) })
                    .task {
                        let s = Self.size(for: g.size)
                        await model.start(session, cols: s.cols, rows: s.rows)
                    }
                    .onChange(of: g.size) { _, size in let s = Self.size(for: size); model.resize(cols: s.cols, rows: s.rows) }
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }

    /// A line as text with its colours; one ground for the whole view.
    static func attributed(_ line: [TerminalScreen.Cell]) -> AttributedString {
        var out = AttributedString()
        var run = "", current: (TerminalScreen.Ink?, Bool) = (nil, false)
        func close() {
            guard !run.isEmpty else { return }
            var piece = AttributedString(run)
            if let ink = current.0 { piece.foregroundColor = color(ink) }
            if current.1 { piece.font = Font(NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)) }
            out += piece
            run = ""
        }
        let text = TerminalScreen.text(line)
        for cell in line.prefix(text.count) {
            if (cell.ink, cell.bold) != current { close(); current = (cell.ink, cell.bold) }
            run.append(cell.char)
        }
        close()
        return out
    }

    /// The 16 colours as macOS's Terminal draws them, then the 256-colour cube and greys.
    static func color(_ ink: TerminalScreen.Ink) -> Color {
        switch ink {
        case .rgb(let r, let g, let b): return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        case .index(let i):
            let base: [(Double, Double, Double)] = [(0, 0, 0), (0.76, 0.21, 0.13), (0.15, 0.74, 0.14), (0.68, 0.68, 0.15),
                                                    (0.29, 0.18, 0.88), (0.83, 0.22, 0.83), (0.2, 0.73, 0.78), (0.8, 0.8, 0.8),
                                                    (0.5, 0.5, 0.5), (0.99, 0.22, 0.12), (0.19, 0.91, 0.13), (0.92, 0.93, 0.14),
                                                    (0.35, 0.2, 1), (0.98, 0.21, 0.97), (0.08, 0.94, 0.94), (0.91, 0.91, 0.91)]
            if i < 16 { let c = base[Int(i)]; return Color(red: c.0, green: c.1, blue: c.2) }
            if i >= 232 { let v = (Double(i - 232) * 10 + 8) / 255; return Color(red: v, green: v, blue: v) }
            let n = Int(i) - 16
            func level(_ x: Int) -> Double { x == 0 ? 0 : (Double(x) * 40 + 55) / 255 }
            return Color(red: level(n / 36), green: level((n / 6) % 6), blue: level(n % 6))
        }
    }
}

/// Takes the keys while the terminal view is in front: each as a terminal
/// sends it (`TerminalSession.bytes`), ⌘V pastes. Only this view's own
/// first responder: never a monitor of its own.
private struct TerminalKeyCatcher: NSViewRepresentable {
    let type: (Data) -> Void

    final class KeyView: NSView {
        var type: (Data) -> Void = { _ in }
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.makeFirstResponder(self) }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); super.mouseDown(with: event) }
        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command) {
                if event.charactersIgnoringModifiers == "v", let s = NSPasteboard.general.string(forType: .string) { type(Data(s.utf8)) }
                else { super.keyDown(with: event) }
                return
            }
            let control = event.modifierFlags.contains(.control)
            if let bytes = TerminalSession.bytes(keyCode: event.keyCode, characters: control ? event.charactersIgnoringModifiers : event.characters,
                                                 control: control) {
                type(bytes)
            }
        }
    }

    func makeNSView(context: Context) -> KeyView { let v = KeyView(); v.type = type; return v }
    func updateNSView(_ v: KeyView, context: Context) { v.type = type }
}
