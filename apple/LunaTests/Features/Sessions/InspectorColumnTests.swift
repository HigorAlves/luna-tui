import Testing
import Foundation
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The inspector never pushes past the window: it keeps the width it was
/// dragged to while the window has room, and narrows when it hasn't, so the
/// thread keeps its share and nothing runs off the right edge.
struct InspectorColumnTests {
    @Test func itKeepsItsWidthWhileTheWindowHasRoom() {
        #expect(InspectorFit.fitted(460, in: 1200) == 460)
        #expect(InspectorFit.fitted(720, in: 1040) == 720)
    }

    @Test func aNarrowWindowNarrowsItAndKeepsTheThreadsShare() {
        // Half a 14" screen, less a 260 pt sidebar: 460 would leave the thread 180.
        #expect(InspectorFit.fitted(460, in: 640) == 640 - InspectorFit.threadShare)
        #expect(InspectorFit.fitted(460, in: 500) == InspectorFit.floor, "never narrower than it can be read")
        #expect(InspectorFit.fitted(460, in: 0) == 460, "not measured yet: as dragged")
    }
}

/// A narrow window shortens a session's top bar, never drops its end: ⋯ and
/// the inspector's toggle stay drawn whole however little room is left.
@MainActor
@Suite(.tags(.ui))
struct SessionHeaderFitTests {
    @Test func theBarsEndSurvivesANarrowWindow() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Timeout for paused hooks")
        s.status = .approval
        s.pendingApproval = AgentApproval(id: "1", kind: .plan, detail: "T", reason: nil, plan: "# T\n")
        s.contextUsed = 76_000; s.contextWindow = 200_000
        let bar = SessionHeader(session: s, branch: "feat/session-docs", ticket: (id: "LUNA-12", title: "Docs"), inspector: .constant(true))
        let narrowest = NSHostingController(rootView: bar.lunaEnvironment()).sizeThatFits(in: CGSize(width: 1, height: 56)).width
        // The padding, ⋯ and the toggle: everything else may give way.
        #expect(narrowest <= 140, "the bar needs \(narrowest) pt at least")
    }
}
