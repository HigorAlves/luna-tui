import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Ask's island views to PNGs, to compare with the plan's mockups and
/// the study: listening, thinking, asking, preview, done and a refusal, each
/// where the island puts it — under the header, the buddy's place on the rail
/// marked — at its own height. The flow is driven through `AskController` on
/// the fakes, never by setting a phase. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/AskSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct AskSnapshot {

    private func write(_ view: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let hosting = NSHostingView(rootView: view.lunaEnvironment())
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private let state = IslandState.shared

    /// A model still reading: it answers only when cancelled.
    final class Held: RequestModel {
        func understand(_ u: String, vocabulary: RequestVocabulary) async throws -> LunaRequest {
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }
    }

    /// A view as the island draws it: its black, 640 wide, the view under the
    /// header row at its own height (`IslandViewStack`), the buddy's disc on the rail.
    private func island(_ view: IslandView, _ content: some View) -> some View {
        let height = IslandConst.viewLayouts[view]!.height
        let own = IslandViewStack.height(of: view)
        let shown = IslandViewStack.fills.contains(view) ? own : IslandViewStack.cardHeight
        return ZStack(alignment: .topLeading) {
            UnevenRoundedRectangle(bottomLeadingRadius: IslandConst.expandedCorner,
                                   bottomTrailingRadius: IslandConst.expandedCorner).fill(Color.black)
            Text("header").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.25))
                .frame(width: IslandConst.expandedWidth, height: IslandContentView.headerHeight)
                .offset(y: IslandContentView.topInset)
            Circle().fill(Color(hex: state.theme.island).opacity(0.85))
                .frame(width: IslandConst.railDiameter, height: IslandConst.railDiameter)
                .offset(x: IslandConst.rail(height: height).x - IslandConst.railDiameter / 2, y: IslandConst.rail(height: height).y - IslandConst.railDiameter / 2)
            content
                .frame(maxWidth: .infinity)
                .frame(height: shown)
                .frame(height: own)
                .padding(.horizontal, IslandContentView.sideInset)
                .offset(y: IslandContentView.topInset + IslandContentView.headerHeight)
        }
        .frame(width: IslandConst.expandedWidth, height: height, alignment: .topLeading)
        .clipped()
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
        .environment(\.colorScheme, .dark)
        .foregroundColor(Color(hex: "#F3F7FC"))
    }

    private func controller(_ replies: LunaRequest..., source: AskVoiceTests.Source = .init(),
                            hands: ActionRunnerTests.Hands = .init()) -> AskController {
        let model = AskControllerTests.Model()
        model.replies = replies
        var world = RequestPlannerTests().world
        world.windows += [RequestPlannerTests().window("Terminal", pid: 4, id: 40, CGRect(x: 200, y: 300, width: 700, height: 400)),
                          RequestPlannerTests().window("Notes", pid: 5, id: 50, CGRect(x: 900, y: 120, width: 400, height: 500))]
        let frozen = world
        return AskController(model: { model }, world: { frozen }, hands: hands, footprints: AskControllerTests.Footprints(),
                             voice: AskVoice(source: source, isBusy: { false }),
                             island: .none, chat: { _ in }, pause: {})
    }

    private func ask(_ ask: AskController) -> some View {
        AskIslandView(ask: ask, accent: .of(state), theme: state.theme, buddyName: "Luna")
    }

    private func done(_ ask: AskController) -> some View {
        AskDoneView(ask: ask, accent: .of(state), theme: state.theme, buddyName: "Luna")
    }

    @Test func renderTheFlow() async throws {
        // Listening: settled words white, the rest grey.
        let source = AskVoiceTests.Source()
        source.settledText = "Arrange my windows"
        source.volatileText = "side by"
        source.level = 0.6
        let listening = controller(source: source)
        listening.voiceDown()
        await listening.settle()
        try write(island(.ask, ask(listening)), "ask-listening")
        listening.cancel()
        await listening.settle()

        // Thinking: what was heard, and the dots, while the model reads it.
        let held = Held()
        let thinking = AskController(model: { held }, world: { RequestPlannerTests().world }, hands: ActionRunnerTests.Hands(),
                                     footprints: AskControllerTests.Footprints(),
                                     voice: AskVoice(source: AskVoiceTests.Source(), isBusy: { false }), island: .none,
                                     chat: { _ in }, pause: {})
        let reading = Task { await thinking.handle("Arrange my windows side by side") }
        while thinking.phase == .idle { await Task.yield() }
        try write(island(.ask, ask(thinking)), "ask-thinking")
        reading.cancel()
        _ = await reading.value

        // Asking: how, four ways.
        let asking = controller(LunaRequest(intent: .arrange))
        await asking.handle("arrange my windows")
        try write(island(.ask, ask(asking)), "ask-asking")

        // Preview: the even grid's four lines.
        await asking.answer(try #require({ if case .asking(let q) = asking.phase { q.options[1] } else { nil } }()))
        try write(island(.ask, ask(asking)), "ask-preview")

        // A long plan: five lines and how many more.
        var many = RequestPlannerTests().world
        many.windows = (0..<8).map { RequestPlannerTests().window("App \($0 + 1)", pid: pid_t(10 + $0), id: CGWindowID(100 + $0),
                                                                  CGRect(x: 100 + $0 * 20, y: 100, width: 600, height: 400)) }
        let manyModel = AskControllerTests.Model(LunaRequest(intent: .arrange, style: .evenGrid))
        let long = AskController(model: { manyModel }, world: { many }, hands: ActionRunnerTests.Hands(),
                                 footprints: AskControllerTests.Footprints(),
                                 voice: AskVoice(source: AskVoiceTests.Source(), isBusy: { false }), island: .none,
                                 chat: { _ in }, pause: {})
        await long.handle("grid")
        try write(island(.ask, ask(long)), "ask-preview-long")

        // Done: the buddy's line, Undo and Save as desk.
        await asking.confirm()
        try write(island(.askDone, done(asking)), "ask-done")

        // Refused, and no engine.
        let refused = controller(LunaRequest(intent: .forbidden, forbidden: .email))
        await refused.handle("email this to Ana")
        try write(island(.askDone, done(refused)), "ask-refused")
        let failed = AskController(model: { nil }, world: { RequestPlannerTests().world }, hands: ActionRunnerTests.Hands(),
                                   footprints: AskControllerTests.Footprints(),
                                   voice: AskVoice(source: AskVoiceTests.Source(), isBusy: { false }), island: .none,
                                   chat: { _ in }, pause: {})
        await failed.handle("arrange")
        try write(island(.askDone, done(failed)), "ask-failed")
    }
}
