import SwiftUI

/// The Agents window's type scale: one setting (Settings → Sessions → Chat
/// text size) and everything else follows it.
struct AgentTypography: Equatable {
    /// What Settings offers.
    nonisolated static let range: ClosedRange<CGFloat> = 11...22

    let body: CGFloat

    nonisolated init(base: CGFloat) {
        body = min(max(base, Self.range.lowerBound), Self.range.upperBound)
    }

    /// Captions, sublines, tool rows.
    var small: CGFloat { body - 2 }
    /// Monospaced text: commands, diffs, output.
    var code: CGFloat { body - 1 }
    /// Section titles inside the thread.
    var heading: CGFloat { body + 1 }
    /// Room between a paragraph's lines.
    var lineSpacing: CGFloat { (body * 0.25).rounded() }

    /// The window's current scale.
    @MainActor static var current: AgentTypography { AgentTypography(base: IslandState.shared.agentsFontSize) }
}
