import LunaMachine
import SwiftUI
import LunaDesign

#if APPSTORE
/// The App Store build has no areas of the machine's.
struct MachineInboxSettings: View {
    var body: some View { EmptyView() }
}
#else
/// Settings → Luna machine while the machine works out the Inbox: whether it
/// notices what needs you, and of what. Off there, the Inbox is still the
/// machine's, and Luna says what it reads of the machine's as before. Nothing
/// is set on the machine but from a click.
struct MachineInboxSettings: View {
    @Environment(MachineConnection.self) private var connection
    private let givenDomain: MachineInboxDomain?
    @State private var problem: String?

    /// A test or snapshot hands in its own domain; Luna reads the connection's.
    init(domain: MachineInboxDomain? = nil) {
        self.givenDomain = domain
    }

    var domain: MachineInboxDomain { givenDomain ?? connection.domains.inbox }

    struct Status: Equatable, Sendable { let pill: String; let detail: String; let isLive: Bool; let isQuiet: Bool }

    nonisolated static func status(enabled: Bool?, refusal: String?, unreadable: Int) -> Status {
        if let refusal { return Status(pill: "Not reachable", detail: "The Inbox shows what was read last.", isLive: false, isQuiet: refusal.isEmpty) }
        let rest = unreadable == 0 ? "" : " \(unreadable == 1 ? "1 item" : "\(unreadable) items") can't be read by this version of Luna."
        switch enabled {
        case true?: return Status(pill: "Works out the Inbox", detail: "The Harness lists what needs you and notices it; Luna draws and says it." + rest, isLive: true, isQuiet: false)
        case false?: return Status(pill: "Works out the Inbox", detail: "The Harness lists what needs you. It notices nothing until that is on." + rest, isLive: true, isQuiet: false)
        case nil: return Status(pill: "Reading", detail: "The Harness's Inbox settings weren't read yet.", isLive: false, isQuiet: true)
        }
    }

    /// The kinds a person would turn off, in the order they press.
    nonisolated static let kinds: [(kind: MachineNotice.Kind, title: String)] = [
        (.needsYou, "A ticket needs you"), (.escalated, "A ticket gave up"), (.gateOverdue, "A gate waited past its time"), (.slack, "Slack asks you"), (.pr, "A pull request asks you"),
        (.stageOverdue, "A stage is past its time"), (.paused, "A ticket is paused by the usage limit"), (.jiraMoved, "An issue was moved in Jira"),
    ]

    var body: some View {
        let state = Self.status(enabled: domain.kept?.enabled, refusal: domain.refusal, unreadable: domain.unreadable)
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "Inbox", symbol: "tray.full")
            MachineCard(pill: state.pill, isLive: state.isLive, detail: state.detail, why: domain.refusal, isQuiet: state.isQuiet) { EmptyView() }
            if let area = domain.kept {
                SettingsCard {
                    SettingsToggleRow(title: "Notices", subtitle: "The buddy says what the Harness notices, once, by the rules of its other lines",
                                      isOn: Binding(get: { area.enabled }, set: { on in send { await domain.change(enabled: on) } }))
                    if area.enabled {
                        ForEach(Self.kinds, id: \.kind) { row in
                            SettingsToggleRow(title: row.title, isOn: Binding(get: { !domain.muted.contains(row.kind) }, set: { on in
                                var muted = domain.muted
                                if on { muted.remove(row.kind) } else { muted.insert(row.kind) }
                                let kept = Self.kinds.map(\.kind).filter(muted.contains)
                                send { await domain.change(muted: kept) }
                            }))
                        }
                    }
                }
                .disabled(domain.refusal != nil || domain.isSwitching)
                if let problem { Text(problem).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true).padding(.leading, 4) }
                SettingsFootnote(text: "Kept by the Harness, for every client of it.")
            }
        }
    }

    private func send(_ change: @escaping @MainActor () async -> String?) {
        Task { problem = await change() }
    }
}
#endif
