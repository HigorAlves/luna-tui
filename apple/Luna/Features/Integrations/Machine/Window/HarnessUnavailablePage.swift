import BuddyEngine
import LunaDesign
import SwiftUI

/// The one page a screen of the Harness's is while the Harness can't be used, like a 404 inside the window: the
/// window and its mode switch stay, the screen's content is this. The buddy (drawn by its engine), a code line, a
/// headline, one sentence, one primary action, one way to Settings, the details folded away. Its words are
/// `HarnessUnavailable.page`'s; design: the "Board without the Harness" canvas, page "Not available page".
struct HarnessUnavailablePage<Accessory: View>: View {
    let page: HarnessUnavailable.Page
    var tryAgain: () -> Void
    var openSettings: () -> Void
    /// What a screen adds under the actions: the board's export of its old local board.
    @ViewBuilder var accessory: () -> Accessory
    @Environment(IslandState.self) private var island
    @State private var detailsOpen = true
    @State private var wave: PreviewCommand?

    init(page: HarnessUnavailable.Page, tryAgain: @escaping () -> Void, openSettings: @escaping () -> Void,
         @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.page = page
        self.tryAgain = tryAgain
        self.openSettings = openSettings
        self.accessory = accessory
    }

    /// The code line's colour: the state the buddy shows, never the theme's but for "no Harness yet".
    static func ink(for buddy: BotState) -> Color {
        switch buddy {
        case .sleeping: InspectorInk.approval
        case .searching: InspectorInk.working
        case .error: InspectorInk.removed
        default: SettingsTheme.accent
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollView {
                    content
                        .frame(maxWidth: 560)
                        .padding(32)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            Divider()
            Text(page.footer).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).frame(height: 40)
        }
        .onAppear { if page.primary == .connect { wave = PreviewCommand(kind: .wave) } }
    }

    private var content: some View {
        VStack(spacing: 0) {
            BuddyPreviewView(buddy: island.buddySettings.buddy, state: page.buddy, cue: .ring, command: wave)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text(page.code)
                .font(.system(size: 12, weight: .semibold, design: .monospaced)).tracking(1.2)
                .foregroundStyle(Self.ink(for: page.buddy))
                .padding(.top, 18)
            Text(page.title)
                .font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            Text(page.line)
                .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            HStack(spacing: 10) {
                button(page.primary, primary: true)
                if let secondary = page.secondary { button(secondary, primary: false) }
            }
            .padding(.top, 22)
            if let note = page.note {
                Text(note).font(.system(size: 12)).foregroundStyle(.tertiary).padding(.top, 10)
            }
            if !page.steps.isEmpty { steps.padding(.top, 26) }
            accessory()
            if !page.details.isEmpty { details.padding(.top, 24) }
        }
    }

    @ViewBuilder private func button(_ action: HarnessUnavailable.Action, primary: Bool) -> some View {
        // Busy is grey, as the study draws "Trying…": a dimmed primary reads as broken.
        let style = InspectorButtonStyle(tone: primary && action != .trying ? .primary : .grey, height: 32, size: 13)
        switch action {
        case .tryAgain:
            Button(action: tryAgain) {
                HStack(spacing: 8) {
                    Text("Try again")
                    if primary { Keycap("↩") }
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(style)
            .modifier(DefaultKey(on: primary))
            .help("Asks the Harness again now")
        case .trying:
            Button(action: {}) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Trying…")
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(style).disabled(true)
        case .connect:
            Button(action: openSettings) {
                HStack(spacing: 8) {
                    Text("Connect a Harness")
                    if primary { Keycap("↩") }
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(style)
            .modifier(DefaultKey(on: primary))
        case .openSettings(let label):
            Button(action: openSettings) { Text(label).padding(.horizontal, 6) }
                .buttonStyle(style)
                .modifier(DefaultKey(on: primary))
        }
    }

    private var steps: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(Array(page.steps.enumerated()), id: \.offset) { i, step in
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: "%02d", i + 1)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                    Text(step).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var details: some View {
        DisclosureGroup(isExpanded: $detailsOpen) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(page.details, id: \.label) { d in
                    GridRow {
                        Text(d.label).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Text(d.value).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            Text("Details").font(.system(size: 12.5, weight: .semibold))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// ↩ answers the page's primary action, and only that one.
private struct DefaultKey: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.keyboardShortcut(.defaultAction) } else { content }
    }
}

/// A key's name in a small box, as the study draws ↩ in the primary button.
private struct Keycap: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.white.opacity(0.22), in: .rect(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

/// A screen of the Harness's, or the page in its place: from the screen's own "set up" (its store's, as each already
/// keys on it) and, in the direct build, the one connection (the environment's, as `Composition` hands it in). A
/// screen's own failure to read (`screenProblem`) is the page only where the screen has no card of its own for it (the board).
struct HarnessGate<Content: View>: View {
    let subject: HarnessUnavailable.Subject
    let isSetUp: Bool
    var screenProblem: String? = nil
    var offersBoardExport = false
    @ViewBuilder var content: () -> Content
    @Environment(IslandState.self) private var island
    #if !APPSTORE
    @Environment(MachineConnection.self) private var connection
    #endif

    var body: some View {
        let facts = self.facts
        if let reason = HarnessUnavailable.reason(facts) {
            if reason == .notSetUp {
                MachineConnectCard(subject: subject.name, plural: subject.plural, offersBoardExport: offersBoardExport)
            } else {
                HarnessUnavailablePage(page: HarnessUnavailable.page(reason, subject: subject, facts: facts),
                                       tryAgain: reconnect, openSettings: { island.openSettings(at: .machine) })
            }
        } else {
            content()
        }
    }

    /// The App Store build has no connection: only "not set up", or the screen's own failure, can show there.
    private var facts: HarnessUnavailable.Facts {
        #if APPSTORE
        HarnessUnavailable.Facts(isSetUp: isSetUp, connection: .live, screenProblem: screenProblem)
        #else
        HarnessUnavailable.Facts(isSetUp: isSetUp, connection: Self.connection(connection.status), problem: connection.problem,
                                 screenProblem: screenProblem, address: connection.address)
        #endif
    }

    #if !APPSTORE
    nonisolated static func connection(_ status: MachineConnection.Status) -> HarnessUnavailable.Connection {
        switch status {
        case .off: .off
        case .connecting: .connecting
        case .live: .live
        case .down: .down
        }
    }
    #endif

    /// Try again: the connection now, with the token as it is.
    private func reconnect() {
        #if !APPSTORE
        connection.reconnect()
        #endif
    }
}
