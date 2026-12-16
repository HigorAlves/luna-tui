import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A held approval carries what it would change (Labs: Session tools, pin
/// 20), for the window's card. In `HeldReplyTests`' serialized suite.
extension HeldReplyTests {
    @Test func aHeldEditCarriesItsDiff() {
        HookServer.shared.releaseAllHeldReplies()
        HookServer.shared.processPermissionRequest(reply: .stream(HookServer.StreamReply { _ in }), payload: [
            "session_id": "pv1", "cwd": "/tmp/demo", "tool_name": "Edit",
            "tool_input": ["file_path": "/tmp/demo/a.swift", "old_string": "x", "new_string": "y\nz"]])
        let held = HookServer.shared.held.approvals.first { $0.sessionId == "pv1" }
        #expect(held?.preview?.added == 2 && held?.preview?.removed == 1)
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        IslandState.shared.pendingApproval = nil
    }
}
