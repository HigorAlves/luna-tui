import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The open island mounts the view it shows and, for the length of its fade,
/// the one it replaced. It used to mount all 23 and show one by opacity.
@MainActor
@Suite(.serialized)
struct IslandMountTests {

    // MARK: - What is mounted

    @Test func onlyTheViewShowingIsMounted() {
        for view in IslandView.allCases {
            #expect(IslandMount(showing: view).views == [IslandMount.slot(view)], "\(view.rawValue)")
        }
    }

    /// Whatever shows and whatever leaves, never more than those two.
    @Test func neverMoreThanTwoViewsAreMounted() {
        for active in IslandView.allCases {
            for leaving in IslandView.allCases {
                let views = IslandMount.views(active: active, leaving: leaving)
                #expect(views.count <= 2, "\(active.rawValue) over \(leaving.rawValue): \(views)")
                #expect(views.contains(IslandMount.slot(active)))
                #expect(views.contains(IslandMount.slot(leaving)))
            }
            #expect(IslandMount.views(active: active, leaving: nil).count == 1)
            #expect(IslandMount.views(active: active, leaving: active).count == 1, "a view does not leave itself")
        }
    }

    @Test func aTabChangeKeepsTheOldViewUntilItsFadeIsOver() {
        var mount = IslandMount(showing: .overview)
        mount.show(.inbox)
        #expect(mount.active == .inbox && mount.leaving == .overview)
        #expect(Set(mount.views) == [.overview, .inbox])
        mount.settle()
        #expect(mount.views == [.inbox])
    }

    /// Two views keep the order the cases are declared in, so they stack the
    /// same way whichever of them is the one leaving.
    @Test func mountedViewsKeepOneOrder() {
        #expect(IslandMount.views(active: .inbox, leaving: .overview)
                == IslandMount.views(active: .overview, leaving: .inbox))
    }

    // MARK: - Home is one view

    /// `.overview` and `.empty` both draw Home. As two mounted views it was
    /// built twice and cross-faded into itself when the first session started
    /// or the last one ended.
    @Test func homeWithSessionsAndWithoutIsOneMountedView() {
        #expect(IslandMount.slot(.empty) == IslandMount.slot(.overview))
        var mount = IslandMount(showing: .overview)
        let before = mount
        mount.show(.empty)
        #expect(mount == before, "the last session ending leaves Home where it is")
        #expect(mount.views.count == 1)
        for view in IslandView.allCases where view != .empty && view != .conversation {
            #expect(IslandMount.slot(view) == view, "\(view.rawValue) draws itself")
        }
    }

    /// The chat fresh and the chat going are one view too: the island grows
    /// under it, and its field keeps the focus and what is typed.
    @Test func theChatAtBothHeightsIsOneMountedView() {
        var mount = IslandMount(showing: .prompt)
        let before = mount
        mount.show(.conversation)
        #expect(mount == before && mount.views == [.prompt])
    }

    // MARK: - Changes that overlap

    /// An arrival waits out the leave, so a view replaced while another is
    /// still fading was not showing yet: it goes, and the fade is left alone.
    @Test func aViewReplacedBeforeItArrivedGoesAtOnce() {
        var mount = IslandMount(showing: .overview)
        mount.show(.inbox)
        mount.show(.plan)
        #expect(mount.active == .plan)
        #expect(mount.leaving == .overview, "still fading: it keeps its place")
        #expect(!mount.views.contains(.inbox))
        #expect(mount.views.count == 2)
    }

    /// Back to the view that was leaving: it is the same mounted view, with
    /// whatever it held, not a new one.
    @Test func goingBackMidFadeKeepsTheSameView() {
        var mount = IslandMount(showing: .prompt)
        mount.show(.inbox)
        mount.show(.prompt)
        #expect(mount.active == .prompt && mount.leaving == .inbox)
        #expect(mount.views.count == 2)
    }

    // MARK: - A tab change and straight back

    /// Every arrival waits out the view before it. One that was only
    /// leaving, and is shown again, was given the same wait: it finished
    /// fading out, waited, and came back — the island empty for a third of
    /// a second in between.
    @Test func aViewGoneBackToMidFadeIsMarkedAsBack() {
        var mount = IslandMount(showing: .overview)
        #expect(!mount.cameBack)
        mount.show(.inbox)
        #expect(!mount.cameBack, "a tab not in the tree arrives the usual way")
        mount.show(.overview)
        #expect(mount.cameBack && mount.active == .overview && mount.leaving == .inbox)
        mount.show(.inbox)
        #expect(mount.cameBack, "and back again: the same")
        mount.settle()
        #expect(!mount.cameBack)
    }

    @Test func aThirdViewDoesNotComeBack() {
        var mount = IslandMount(showing: .overview)
        mount.show(.inbox)
        mount.show(.plan)
        #expect(!mount.cameBack)
        mount.settle()
        mount.show(.overview)
        #expect(!mount.cameBack, "its fade was over: it is mounted anew, and waits")
    }

    @Test func aViewThatCameBackDoesNotWaitOutALeave() {
        #expect(IslandViewStack.animation(shown: true, cameBack: true, reduceMotion: false)
                == Motion.contentIn(false, waits: false))
        #expect(IslandViewStack.animation(shown: true, cameBack: false, reduceMotion: false) == Motion.contentIn(false))
        #expect(Motion.contentIn(false, waits: false) != Motion.contentIn(false))
        for cameBack in [true, false] {
            #expect(IslandViewStack.animation(shown: false, cameBack: cameBack, reduceMotion: false) == Motion.contentOut(false))
        }
    }

    @Test func showingTheViewAlreadyShownChangesNothing() {
        var mount = IslandMount(showing: .plan)
        mount.show(.plan)
        #expect(mount == IslandMount(showing: .plan))
    }

    // MARK: - The fade and the unmount move together

    /// The old view is unmounted by a timer, not by its animation ending, so
    /// the timer has to outlast the fade whatever the fade is set to.
    @Test func theOldViewOutlastsItsFade() {
        for reduceMotion in [false, true] {
            #expect(IslandViewStack.unmountDelay(reduceMotion: reduceMotion) > Motion.contentLeave(reduceMotion))
        }
    }

    // MARK: - Laid out once

    /// A view is laid out at its own height from the moment it is mounted,
    /// whatever the island's height is on its way there, and the shape
    /// reveals it. Settled, that is the height it always had: the island's
    /// less the header and the insets.
    @Test func everyViewIsAsTallAsItsOwnLayout() {
        #expect(IslandContentView.chrome == 52)
        for view in IslandView.allCases {
            #expect(IslandViewStack.height(of: view) == IslandConst.viewLayouts[view]!.height - 52, "\(view.rawValue)")
            #expect(IslandViewStack.height(of: view) >= IslandViewStack.cardHeight, "\(view.rawValue) fits its card")
        }
        #expect(IslandViewStack.cardHeight == 98)
        #expect(IslandViewStack.fills == [.prompt, .conversation, .mail, .session, .sessionDone, .claude, .inbox, .snapping, .snapFill, .parked, .ask, .plan, .capture])
    }

    /// The content is given the tallest view's height once, and one clip on
    /// the container that is always there follows the shape: a clip on each
    /// branch stopped following it the moment the branch was removed.
    @Test func theContentIsLaidOutOnceAndClippedInOnePlace() throws {
        #expect(IslandContainer.contentHeight == IslandConst.viewLayouts.values.map(\.height).max())
        let source = try String(contentsOfFile: LunaSources.path("IslandRootView.swift"), encoding: .utf8)
        #expect(source.components(separatedBy: ".clipShape(").count - 1 == 1)
        #expect(!source.contains("height: islandHeight"), "nothing is framed to the size being animated")
    }

    // MARK: - Every view still draws

    private func draws(_ view: some View) -> Bool {
        let renderer = ImageRenderer(content: view.frame(width: IslandConst.expandedWidth, height: 248).background(Color.black)
            .environment(\.colorScheme, .dark).lunaEnvironment())
        return renderer.cgImage != nil
    }

    /// Mounting on demand means a view's first layout is now the moment it is
    /// asked for: each has to build from nothing.
    @Test func everyIslandViewDrawsWhenMountedAlone() {
        for view in IslandView.allCases {
            #expect(draws(IslandViewContent(view: view, state: .shared)), "\(view.rawValue)")
        }
    }

    @Test func theOpenIslandDrawsTheViewItStartsOn() {
        #expect(draws(IslandContentView(state: .shared)))
    }

    // MARK: - The stack itself, hosted

    /// Which view the hosted stack is asked to show. The island's own
    /// `IslandState.view` is left alone: other suites read it while this waits.
    @Observable final class Shown {
        var view: IslandView = .overview
    }

    private struct HostedStack: View {
        let shown: Shown
        var body: some View {
            IslandViewStack(view: shown.view, state: .shared).frame(width: IslandConst.expandedWidth, height: 248)
        }
    }

    /// Waits for something the run loop has to get round to.
    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<150 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// The pure type says what should be mounted; this holds the views to
    /// it. The composer begins an email in `onAppear`, the one trace a mount
    /// leaves: none while Home shows, one when its tab is shown, another
    /// when it is shown again after its fade.
    @Test func aTabIsMountedWhenShownAndUnmountedOnceItHasFaded() async throws {
        let state = IslandState.shared, drafts = IslandDrafts.shared
        let saved = (state.droppedFile, drafts.mail)
        defer { state.droppedFile = saved.0; drafts.mail = saved.1 }
        func drop(_ name: String) { state.droppedFile = DroppedFile(url: URL(fileURLWithPath: "/tmp/\(name)"), name: name) }

        drafts.mail = MailDraft()
        drop("first.pdf")

        // Off every screen: SwiftUI runs the tree, nobody sees a window.
        let shown = Shown()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: IslandConst.expandedWidth, height: 248),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HostedStack(shown: shown).lunaEnvironment())
        window.orderFrontRegardless()
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(300))
        #expect(drafts.mail.subject.isEmpty, "Home shows: the composer is not in the tree")

        shown.view = .mail
        #expect(try await eventually { drafts.mail.subject == "first.pdf" }, "shown, so mounted")

        shown.view = .overview
        try await Task.sleep(for: .seconds(IslandViewStack.unmountDelay(reduceMotion: true) + 1))
        drop("second.pdf")
        #expect(drafts.mail.subject == "first.pdf", "not shown again yet")

        shown.view = .mail
        #expect(try await eventually { drafts.mail.subject == "second.pdf" },
                "its fade over, it had been unmounted: this is a new composer")
    }

    // MARK: - The notch

    /// The closed island is cut to the notch, which is another size on
    /// another screen; the container read it only when the mode changed.
    /// The notch is part of what the island draws from, and a change of it
    /// alone is followed at once, with no animation.
    @Test func theIslandFollowsTheNotchWhenItChanges() throws {
        let here = IslandShell(mode: .compact, view: .overview, notch: CGSize(width: 184, height: 32))
        let there = IslandShell(mode: .compact, view: .overview, notch: CGSize(width: 210, height: 38))
        #expect(here != there)
        #expect(there.size == CGSize(width: 210 + 2 * IslandConst.earWidth, height: 38))
        #expect(here.animation(to: there, reduceMotion: false) == nil)
        let source = try String(contentsOfFile: LunaSources.path("IslandRootView.swift"), encoding: .utf8)
        #expect(source.contains(".onChange(of: target)"))
        #expect(source.contains("notch = CGSize(width: state.notchWidth, height: state.notchHeight)"))
    }

    /// A view that refreshes in `onAppear` used to do it once per open,
    /// hidden; mounted on demand it would do it again on top of the tab's own
    /// refresh in `IslandState.open(_:)`.
    @Test func aTabIsRefreshedByTheCodeThatOpensIt() throws {
        let today = try String(contentsOfFile: LunaSources.path("TodayIslandView.swift"), encoding: .utf8)
        let sessions = try String(contentsOfFile: LunaSources.path("SessionsTabView.swift"), encoding: .utf8)
        // Neither spelling, the singleton's or an injected one, refreshes from the view's onAppear.
        #expect(!today.contains(".onAppear { CalendarService.shared.refresh() }") && !today.contains(".onAppear { calendar.refresh() }"))
        #expect(!sessions.contains(".onAppear { UsageTracker.shared.scanNow() }") && !sessions.contains(".onAppear { usage.scanNow() }"))
        let header = try String(contentsOfFile: LunaSources.path("IslandHeader.swift"), encoding: .utf8)
        // `open(_:)` is handed the two services (defaults `.shared`) and refreshes the tab it opens.
        #expect(header.contains("usage: UsageTracker = .shared, calendar: CalendarService = .shared"))
        #expect(header.contains("case .today: calendar.refresh()"))
        #expect(header.contains("case .sessions: usage.scanNow()"))
    }

    private var repoRoot: String {
        // LunaTests/Views/IslandMountTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }

    /// A third view while one is still leaving usually replaces a view that
    /// had not arrived yet. Not when that view is on screen after all.
    @Test func aViewOnScreenLeavesByFadingEvenWhileAnotherIsLeaving() {
        // It came back, so it never stopped being seen.
        var mount = IslandMount(showing: .overview)
        mount.show(.claude)
        mount.show(.overview)
        #expect(mount.cameBack)
        mount.show(.inbox)
        #expect(mount.leaving == .overview, "cut at full strength otherwise")

        // Arrivals do not wait under Reduce Motion: the second view is already half there.
        var reduced = IslandMount(showing: .overview)
        reduced.show(.claude, arrivalsWait: false)
        reduced.show(.inbox, arrivalsWait: false)
        #expect(reduced.leaving == .claude)

        // The ordinary case is unchanged: the view that had not arrived goes at once.
        var waiting = IslandMount(showing: .overview)
        waiting.show(.claude)
        waiting.show(.inbox)
        #expect(waiting.leaving == .overview)
    }

}
