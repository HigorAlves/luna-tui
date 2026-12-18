import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// Renders the review block of a Result tab to PNGs, light and dark: as drafted, then with changes.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/ReviewSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ReviewSnapshot {
    private static let patch = """
    @@ -276,6 +276,8 @@ export const participantReviewersSchemaOf = <T extends z.ZodTypeAny>(item: T) =>
       items: z.array(item),
       total: z.number(),
    -  reviewed: z.boolean(),
    +  reviewed: z.boolean().optional(),
    +  groupId: z.string().optional(),
       next: z.string().nullable(),
       version: z.number(),
     });
    """

    private static let draft = ReviewDraft(event: .comment, body: "Checked against DISC-1017: the PR marks CA rater groups reviewed, has Manage raters offer add and move only into reviewed editable groups, refuses each unreviewed group in the post-launch add with a readable message, and lets the Deal Team fan-out through with `allowUnreviewedGroups`. I read the dialog, the list, add and move use cases, the DI wiring, the OpenAPI schemas and the other callers. I raised 0 findings and asked no reviewers. Findings: 2 suggestions.", comments: [
        .init(path: "packages/application/src/cycle/reviewers/dto.ts", line: 279, side: "RIGHT", body: "[Suggestion] reviewed: `z.boolean().optional()` sits in the shared schema. Because of that, the admin OpenAPI documents a field the admin read never sets. Remove it from the base."),
        .init(path: "packages/application/src/cycle/reviewers/dto.ts", line: 277, side: "LEFT", body: "[Blocker] The old field was required here.", unsure: true),
        .init(path: "packages/application/src/cycle/participation/ClientPostLaunchRatersUseCases.ts", line: 129, side: "RIGHT", body: "[Nit] possible duplicated code: put one `isGroupReviewed` in postLaunchRules.ts."),
    ], threadReplies: [.init(threadId: "T1", body: "Fixed in abc123.", resolve: true, path: "apps/client/src/Dialog.tsx", line: 40)])

    private func write(_ name: String, _ edit: (ReviewEditor) -> Void) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let rig = MachineBoardRig(tickets: [TicketJSON.wire([:])])
        try await rig.live()
        let store = rig.store
        let workspace = TicketWorkspace(id: TicketJSON.id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }, approver: { nil }))
        workspace.reviewPatches = ["packages/application/src/cycle/reviewers/dto.ts": .text(Self.patch), "packages/application/src/cycle/participation/ClientPostLaunchRatersUseCases.ts": .unreadable]
        edit(workspace.verbs.reviewEditor)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = TicketReviewDraft(review: Self.draft, workspace: workspace, canEdit: true).padding(20).frame(width: 900, height: 1100, alignment: .topLeading)
                .background(SettingsTheme.page).tint(SettingsTheme.accent).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment()
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: 900, height: 1100)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            window.close()
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    @Test func renderTheReview() async throws {
        try await write("review-drafted") { _ in }
        try await write("review-edited") { editor in
            editor.change(Self.draft) { $0.setEvent(.requestChanges); $0.setComment(at: 0, "[Suggestion] Remove it from the base schema."); $0.remove(commentAt: 1); $0.setBody("Two suggestions, no blockers.") }
        }
    }
}
