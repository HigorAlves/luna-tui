import SwiftUI
import LunaDesign
import AppKit

/// A session in its own window (Labs: Session tools): its thread and its
/// composer, an `NSWindow` of Luna's that snapping frames like the board's
/// (`OwnWindows`), so it sits beside the editor. One window a session; asked
/// again, it comes forward. In the Dock while open (`DockPresence`). Never in the test host.
@MainActor
final class SessionWindows: NSObject, NSWindowDelegate {
    static let shared = SessionWindows()

    private let dock: DockPresence
    init(dock: DockPresence = .shared) {
        self.dock = dock
        super.init()
    }

    private var windows: [UUID: NSWindow] = [:]

    static let size = NSSize(width: 640, height: 760)
    static let minSize = NSSize(width: 420, height: 420)

    func open(_ id: UUID, title: String) {
        if let w = windows[id] {
            if w.isMiniaturized { w.deminiaturize(nil) }
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        guard !HookServer.isTestHost else { return }
        let hosting = NSHostingController(rootView: SessionWindowView(sessionId: id).lunaEnvironment())
        hosting.sizingOptions = []
        let win = NSWindow(contentViewController: hosting)
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.title = title
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.contentMinSize = Self.minSize
        win.setContentSize(Self.size)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        windows[id] = win
        dock.opened(win)
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = windows.first(where: { $0.value === window })?.key else { return }
        windows[id] = nil
        dock.closed(window)
    }
}

/// What the session's own window shows: the band (its name and state), the
/// thread, the composer. The same store and paths as Luna's window.
struct SessionWindowView: View {
    let sessionId: UUID
    @Environment(AgentSessionStore.self) private var store
    @State private var draft = ""
    @State private var attachments: [URL] = []
    @State private var kind: AgentKind = .claudeCode
    @State private var folder: URL?
    @State private var failure: String?

    /// Past the traffic lights, which sit over the band.
    nonisolated static let lightsInset: CGFloat = 64

    var body: some View {
        Group {
            if let session = store.sessions.first(where: { $0.id == sessionId }) {
                VStack(spacing: 0) {
                    WindowBand {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(session.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Label(session.cwd.lastPathComponent, systemImage: "folder")
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        StatusPill(label: session.statusLabel, hex: session.status.hex)
                    } trailing: { EmptyView() }
                    .environment(\.bandLeadingInset, Self.lightsInset)
                    AgentThreadView(session: session, sessionTools: true).id(session.id)
                    AgentComposer(draft: $draft, newKind: $kind, newFolder: $folder, attachments: $attachments, session: session,
                                  catalog: store.catalog,
                                  onSend: { send(to: session.id, steer: false) }, onSteer: { send(to: session.id, steer: true) },
                                  onStop: { Task { await store.interrupt(session.id) } },
                                  onModel: { m in Task { try? await store.setModel(m, for: session.id) } },
                                  onMode: { m in Task { try? await store.setMode(m, for: session.id) } },
                                  sessionTools: true)
                }
            } else {
                ContentUnavailableView("This session was closed", systemImage: "rectangle.stack",
                                       description: Text("Restore it from Previous sessions in Luna's window."))
            }
        }
        .frame(minWidth: SessionWindows.minSize.width, minHeight: SessionWindows.minSize.height)
        .background(SettingsTheme.page)
        .ignoresSafeArea(edges: .top)
        .tint(SettingsTheme.accent)
        .alert("Could not send", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    /// The window's own send, through the store's: the words, the files as their paths.
    private func send(to id: UUID, steer: Bool) {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let text = Attachments.compose(text: typed, attachments: attachments)
        draft = ""; attachments = []
        Task {
            do { try await store.send(text, to: id, steer: steer) }
            catch { if draft.isEmpty { draft = typed }; failure = error.localizedDescription }
        }
    }
}
