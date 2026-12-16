import Foundation
import LunaDesign

/// Which island views are in the tree: the one showing and, while it fades
/// out, the one it replaced. Never more than two.
///
/// All 23 used to be mounted for as long as the island was open, one shown by
/// opacity: every open laid out 23 trees on each frame of its spring, hidden
/// tabs ran their `onAppear`, and each hook event re-ran a dozen bodies nobody
/// was looking at.
struct IslandMount: Equatable {
    /// The view showing.
    private(set) var active: IslandView
    /// The view on its way out, until `settle()`.
    private(set) var leaving: IslandView?
    /// The view showing is one that was on its way out: the user went to
    /// another tab and straight back. It never left the tree, so it comes
    /// back from wherever its fade had got to. Given the wait every arrival
    /// has — for the view before it to leave — it finished fading out first
    /// and the island stood empty for a third of a second.
    private(set) var cameBack = false

    init(showing view: IslandView) {
        active = Self.slot(view)
    }

    /// The mounted view that draws a case. Home with sessions and Home
    /// without are one view: as two it was built twice, and cross-faded into
    /// itself when the first session started or the last one ended.
    /// The chat, fresh or with a conversation going, is one view too: its
    /// field keeps the focus as the island grows.
    static func slot(_ view: IslandView) -> IslandView {
        switch view {
        case .empty: .overview
        case .conversation: .prompt
        default: view
        }
    }

    /// What is mounted for a view showing and one leaving, in the order the
    /// cases are declared so two views always stack the same way.
    static func views(active: IslandView, leaving: IslandView?) -> [IslandView] {
        let shown = slot(active), old = leaving.map(slot)
        return IslandView.allCases.filter { $0 == shown || $0 == old }
    }

    var views: [IslandView] { Self.views(active: active, leaving: leaving) }

    /// Shows `view`; the one it replaces starts leaving.
    ///
    /// A view replaced while another is still leaving has usually not arrived
    /// yet — an arrival waits out the leave — so it goes at once, and the one
    /// still fading keeps its place. Not when it is on screen after all: it
    /// had come back, or arrivals do not wait (Reduce Motion). Then it is the
    /// one seen leaving, or it would be cut at full strength.
    mutating func show(_ view: IslandView, arrivalsWait: Bool = true) {
        let next = Self.slot(view)
        guard next != active else { return }
        let returning = leaving == next
        let onScreen = cameBack || !arrivalsWait
        if leaving == nil || returning || onScreen { leaving = active }
        cameBack = returning
        active = next
    }

    /// The leaving view's fade is over: only the one showing stays.
    mutating func settle() {
        leaving = nil
        cameBack = false
    }
}
