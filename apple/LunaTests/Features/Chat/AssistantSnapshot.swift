import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the chat with each engine's badge, the row that replaces the
/// input when nothing can answer, "Ask Claude", and Settings → Assistant,
/// to PNGs for a person to compare with docs/design/island/island-redesign.html.
/// Drawn through an `NSHostingView`: buttons and switches are AppKit
/// controls, which `ImageRenderer` can't draw. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/AssistantSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct AssistantSnapshot {

    private func write(_ view: some View, _ name: String, appearance: NSAppearance.Name = .darkAqua) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let hosting = NSHostingView(rootView: view.lunaEnvironment())
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// The chat as the island holds it (`IslandContentView`): `IslandConst.expandedWidth` wide, the
    /// Chat tab's height, under the header, the buddy on the rail.
    private func chat(_ state: IslandState, route: AssistantRoute) -> some View {
        let height = IslandConst.viewLayouts[.prompt]!.height
        return ZStack(alignment: .topLeading) {
            IslandShape(width: IslandConst.expandedWidth, height: height, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            VStack(spacing: 0) {
                IslandHeader(state: state).frame(height: IslandContentView.headerHeight)
                PromptView(state: state, route: route)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.horizontal, 10)
            }
            .padding(.top, IslandContentView.topInset)
            .padding(.bottom, IslandContentView.bottomInset)
            .foregroundColor(Color(hex: "#F3F7FC"))
            .frame(width: IslandConst.expandedWidth, height: height)
            BotPlacement(state: state, islandW: IslandConst.expandedWidth, islandH: height)
        }
        .frame(width: IslandConst.expandedWidth, height: height, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
        .environment(\.colorScheme, .dark)
    }

    @Test func renderTheChat() throws {
        let state = IslandState.shared
        let saved = (state.chatHistory, state.chatError, state.chatAskOther, state.promptContext, state.mode, state.view)
        defer {
            (state.chatHistory, state.chatError, state.chatAskOther, state.promptContext) = (saved.0, saved.1, saved.2, saved.3)
            state.setMode(saved.4); state.setView(saved.5)
        }
        state.setMode(.expanded)
        state.setView(.prompt)
        state.promptContext = .window(appName: "Safari", title: "escale.fr/lisbonne", url: nil)
        let question = ChatMessage(role: .user, content: "Is this hotel close enough to walk to the old town?")
        let answer = "Yes. It's about 12 minutes on foot to Alfama, mostly downhill on the way there and uphill back."

        for engine in [AssistantEngine.onDevice, .privateCloud, .claude] {
            state.chatHistory = [question, ChatMessage(role: .assistant, content: answer, engine: engine)]
            state.chatError = nil
            try write(chat(state, route: .engine(engine, notice: nil)), "chat-\(engine.rawValue)")
        }

        let reset = Date().addingTimeInterval(3 * 3600)
        state.chatHistory = [question, ChatMessage(role: .assistant, content: answer, engine: .onDevice,
                                                   notice: AssistantNotice.privateCloudQuota(resetDate: reset).message)]
        try write(chat(state, route: .engine(.onDevice, notice: nil)), "chat-quota-notice")

        state.chatHistory = [ChatMessage(role: .user, content: "What does this PDF say about the deposit?")]
        state.chatError = ChatEngineError.needsClaude.localizedDescription
        state.chatAskOther = .claude
        try write(chat(state, route: .engine(.onDevice, notice: nil)), "chat-ask-claude")

        state.chatHistory = []
        state.chatError = nil
        state.chatAskOther = nil
        state.promptContext = nil
        let reasons: [(String, AssistantUnavailable)] = [("off", .apple(.appleIntelligenceNotEnabled)),
                                                         ("not-ready", .apple(.modelNotReady)),
                                                         ("not-eligible", .apple(.deviceNotEligible)),
                                                         ("no-key", .notReady(.claude, .apiKey))]
        for (name, reason) in reasons {
            try write(chat(state, route: .unavailable(reason)), "chat-unavailable-\(name)")
        }
    }

    @Test func renderTheAssistantPane() throws {
        let state = IslandState.shared
        let saved = state.assistantEngine
        defer { state.assistantEngine = saved }
        let cases: [(String, AppleAvailability, Bool)] = [("ready", .available, true),
                                                          ("off-macos26", .unavailable(.appleIntelligenceNotEnabled), false)]
        for (name, apple, cloud) in cases {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let pane = AssistantPane(state: state, flash: { _ in },
                                         apple: apple, privateCloudSupported: cloud,
                                         signIn: [.claude: .signedOut, .codex: .signedIn(plan: "ChatGPT")])
                    .padding(28)
                    .frame(width: 556)
                    .background(SettingsTheme.page)
                try write(pane, "assistant-pane-\(name)-\(look)", appearance: appearance)
            }
        }
    }
}
