import Testing
import LunaDesign
import SwiftUI
import AppKit
import SwiftData
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Write with Luna's surfaces to PNGs, to compare with the plan's
/// mockups: the polish card in both looks, the notch's Speak and Coach views,
/// and Settings → Writing light and dark. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/WritingSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct WritingSnapshot {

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

    private let text = "hey team, i pushed the fix for the login bug, it should of been in yesterdays build but their was a flaky test that block the merge."

    private func session() -> WritingService {
        let service = WritingService(model: WritingServiceTests.FakeModel(), bridge: WritingServiceTests.FakeBridge(),
                                     system: WritingServiceTests.FakeSystem(), settings: { WritingSettings() },
                                     preference: { .auto }, privateCloudOn: { true })
        var fixes = WordDiff.fixes(original: text, corrected: "Hey team, I pushed the fix for the login bug. It should have been in yesterday's build, but there was a flaky test that blocked the merge.")
        if let i = fixes.firstIndex(where: { $0.replacement == "have" }) {
            fixes[i].why = "After \"should\", the verb is \"have\". \"Of\" only sounds the same."
        }
        var s = PolishSession(source: SourcedText(text: text, origin: .selection, appName: "Slack"), fixes: fixes)
        s.focus = fixes.firstIndex { $0.replacement == "have" } ?? 0
        s.status = .ready
        s.engine = .onDevice
        s.tone = ["friendly", "rushed"]
        service.session = s
        return service
    }

    /// A content view inside the island's black, 640 wide, the read height.
    private func island(_ content: some View) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: IslandConst.expandedCorner).fill(Color.black)
            content
        }
        .frame(width: IslandConst.expandedWidth, height: IslandConst.read)
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
        .environment(\.colorScheme, .dark)
    }

    @Test func renderTheCard() throws {
        let service = session()
        let desk = { (look: WritingSettings.Look) in
            PolishCardView(service: service, look: look).padding(20).background(Color(hex: "#4A5B72"))
        }
        try write(desk(.island), "card-island")
        try write(desk(.glass), "card-glass-dark")
        try write(desk(.glass), "card-glass-light", appearance: .aqua)
        var rewriting = service.session!
        rewriting.mode = .rewrite(.professional)
        rewriting.rewrites = ["Hey team, I pushed the fix for the login bug. It should have been in yesterday's build, but a flaky test blocked the merge."]
        rewriting.defaultTone = .friendlier
        service.session = rewriting
        try write(desk(.island), "card-rewrite")
    }

    @Test func renderTheNotch() throws {
        try write(island(WriteIslandView(service: session())), "notch-write")

        let speak = SpeakController(source: SpeakControllerTests.FakeSource(), model: SpeakControllerTests.TidyModel())
        speak.phase = .dictated(.init(heard: "so um I think we should uh move the demo to Thursday because the build isn't isn't ready yet",
                                      text: "I think we should move the demo to Thursday, because the build isn't ready yet.",
                                      fillers: 3, repeats: 1, appName: "Notion"))
        try write(island(SpeakIslandView(speak: speak)), "notch-dictated")
        speak.phase = .practiced(.init(heard: "", metrics: SpeechMetrics(wordsPerMinute: 171, pace: .fast, fillers: ["um": 3, "like": 2, "you know": 1],
                                                                          longestPause: 2.4, repeats: 2, seconds: 48),
                                       better: "Yesterday I fixed the login bug. Today I'm on the export screen. I'm blocked on API access.",
                                       tip: "Stop at each full stop. Aim for about 150.", missed: nil, passage: nil))
        try write(island(SpeakIslandView(speak: speak)), "notch-practice")

        let container = try ModelContainer(for: Schema(versionedSchema: LunaSchemaV2.self),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let coach = WritingCoach(context: ModelContext(container), device: "snap", settings: { WritingSettings() })
        let fix = { (rule: String) in Fix(range: NSRange(location: 0, length: 1), original: "a", replacement: "b", kind: .grammar,
                                           why: "", rule: rule, source: .model) }
        coach.recordTaken(Array(repeating: fix("since or for"), count: 7) + Array(repeating: fix("missing the"), count: 5)
                          + Array(repeating: fix("run-on sentences"), count: 4), text: "x")
        coach.recordTalk(seconds: 1320)
        coach.lesson = Lesson(rule: "since or for", title: "Since or for",
                              text: "Since + when it started: since Monday. For + how long: for three days.",
                              drills: ["I've worked here since two years."], answers: ["I've worked here for two years."])
        try write(island(CoachIslandView(coach: coach)), "notch-coach")
    }

    @Test func renderTheSettingsPane() throws {
        let pane = { WritingPane(state: IslandState.shared, flash: { _ in })
            .padding(28).frame(width: 640).background(SettingsTheme.page) }
        try write(pane(), "settings-writing-light", appearance: .aqua)
        try write(pane(), "settings-writing-dark")
    }
}
