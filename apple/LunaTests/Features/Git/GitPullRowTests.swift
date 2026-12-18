import AppKit
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A row in a narrow list while the machine reads: the account's tag, then the repository, give way before the title.
@MainActor
@Suite(.tags(.ui))
struct GitPullRowTests {
    /// The list's row at the window's smallest: 1100 less the sidebar's 260 and the inspector's 400, its insets off.
    private static let narrow: CGFloat = 1100 - 260 - 400 - 2 * 14 - 2 * 10

    private func row(account: String? = "higor-acme", checkout: Bool = true) -> GitPullRow {
        var pr = GitInboxTests.pr(212, repo: "HigorAlves/pandacode")
        pr.machine = MachinePullFacts(split: .reviewRequested, account: .id("c2"), mine: false)
        return GitPullRow(pull: GitInboxTests.pull(pr, asked: true, checkout: checkout), selected: false, now: Date(), repoHex: "#888888", account: account)
    }

    /// The widest layout that fits, as `ViewThatFits` picks it.
    private func fit(_ row: GitPullRow, _ width: CGFloat) -> GitPullRow.Step? {
        row.steps.first { NSHostingView(rootView: row.columns($0).lunaEnvironment()).fittingSize.width <= width }
    }

    private func width(_ row: GitPullRow, _ step: GitPullRow.Step) -> CGFloat {
        NSHostingView(rootView: row.columns(step).lunaEnvironment()).fittingSize.width
    }

    /// Every row carries a tag (a task, a clone, Checked out or No checkout), so the narrowest step is always there.
    @Test func theyGiveWayInOrder() {
        #expect(row().steps == [.whole, .noAccount, .noRepository, .tight])
        #expect(row(account: nil).steps == [.whole, .noRepository, .tight])
        #expect(row(checkout: false).steps == [.whole, .noAccount, .noRepository, .tight])
    }

    @Test func eachStepLeavesRoomForTheTitle() {
        #expect(fit(row(), 900) == .whole && fit(row(checkout: false), 900) == .whole)
        let r = row()
        #expect(fit(r, width(r, .whole) - 1) == .noAccount, "the account's tag first")
        #expect(fit(r, width(r, .noAccount) - 1) == .noRepository, "then the repository, its dot kept")
        #expect(fit(r, width(r, .noRepository) - 1) == .tight, "then the tag to its glyph alone")
        #expect(fit(row(account: nil), width(row(account: nil), .whole) - 1) == .noRepository)
        #expect(fit(row(), Self.narrow) == .tight && fit(row(checkout: false), Self.narrow) == .tight)
    }

    @Test func theTitlesRoomIsEighteenCharacters() {
        for title in ["Warm agents keep their MCP host", "fix(hooks): the notch lets go", "refactor(agents): the control protocol"] {
            let width = (String(title.prefix(18)) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
            #expect(width <= GitPullRow.titleRoom, "\(title)")
        }
    }
}
