import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The layers a window's keys go through: panes side by side, a popup over
/// what it isn't inside of, an overlay over everything; nothing is heard
/// while someone types.
@MainActor
struct KeyRouterTests {
    private let a = KeyInput(KeyStroke("a"))

    private func desk(_ name: String, _ heard: Heard) -> (KeyDesk, KeySource) {
        (KeyDesk(wait: { _ in }), KeySource([.surface(DemoKeys.self, facts: { .init() }) { action, _ in heard.ran.append("\(name) \(action)") }]))
    }

    @MainActor final class Heard { var ran: [String] = [] }

    /// What came by itself has been there a while.
    private func settled(_ router: KeyRouter) {
        let later = router.now().addingTimeInterval(10)
        router.now = { later }
    }

    @Test func aPopupHearsInPlaceOfWhatItCovers() {
        let router = KeyRouter(), heard = Heard()
        let (board, b) = desk("board", heard), (ticket, t) = desk("ticket", heard)
        board.attach(to: router, b)
        let token = ticket.attach(to: router, t, kind: .modal)
        #expect(router.take(a, typing: false) && heard.ran.isEmpty, "no press opened it: not for a moment")
        settled(router)
        #expect(router.take(a, typing: false))
        #expect(heard.ran == ["ticket start"] && board.cover == .other && ticket.cover == .none)
        #expect(!router.take(KeyInput(KeyStroke("Q")), typing: false), "a key the popup doesn't know is nobody's under it")
        ticket.detach(token)
        _ = router.take(a, typing: false)
        #expect(heard.ran == ["ticket start", "board start"] && board.cover == .none)
    }

    @Test func panesSideBySideKeepTheirClicksAndTheOneUsedLastHears() {
        let router = KeyRouter(), heard = Heard()
        let (list, l) = desk("list", heard), (detail, d) = desk("detail", heard)
        list.attach(to: router, l)
        let token = detail.attach(to: router, d)
        #expect(list.cover == .none && detail.cover == .none)
        _ = router.take(a, typing: false)
        #expect(list.fire(list.table.footer(1)[0]), "a click in the other pane")
        _ = router.take(a, typing: false)
        #expect(heard.ran == ["detail start", "list start", "list start"])
        detail.raise()
        _ = router.take(a, typing: false)
        detail.detach(token)
        _ = router.take(a, typing: false)
        #expect(heard.ran.suffix(2) == ["detail start", "list start"])
    }

    /// A child view appears before its parent.
    @Test(arguments: [true, false])
    func aPopupInsideASurfaceIsOverItWhoeverCameFirst(_ childFirst: Bool) {
        let router = KeyRouter(), heard = Heard()
        let (parent, p) = desk("parent", heard), (child, c) = desk("child", heard), outer = UUID()
        if childFirst { child.attach(to: router, c, kind: .modal, inside: [outer]) }
        parent.attach(to: router, p, kind: .modal, place: outer)
        if !childFirst { child.attach(to: router, c, kind: .modal, inside: [outer]) }
        settled(router)
        _ = router.take(a, typing: false)
        #expect(heard.ran == ["child start"])
        #expect(parent.cover == .child && child.cover == .none, "the parent's content holds it: not switched off whole")
        #expect(!parent.fire(parent.table.footer(1)[0]) && router.notice == "Close what is open first")
    }

    @Test func aPaneInsideASurfaceIsPartOfIt() {
        let router = KeyRouter(), heard = Heard()
        let (parent, p) = desk("parent", heard), (child, c) = desk("child", heard), outer = UUID()
        child.attach(to: router, c, inside: [outer])
        parent.attach(to: router, p, place: outer)
        #expect(parent.cover == .none && child.cover == .none)
        _ = router.take(a, typing: false)
        #expect(heard.ran == ["child start"], "the inner one hears though it appeared first")
    }

    @Test func aPaneInsideAPopupIsPartOfIt() {
        let router = KeyRouter(), heard = Heard()
        let (board, b) = desk("board", heard), (popup, p) = desk("popup", heard), (pane, i) = desk("pane", heard), place = UUID()
        pane.attach(to: router, i, inside: [place])
        popup.attach(to: router, p, kind: .modal, place: place)
        board.attach(to: router, b)
        #expect(pane.cover == .none && popup.cover == .none && board.cover == .other)
        pane.raise()
        settled(router)
        _ = router.take(a, typing: false)
        #expect(heard.ran == ["pane start"])
    }

    @Test func anOverlayIsOverEveryLayerWhateverItsDepthAndWhateverComesAfter() {
        let router = KeyRouter(), heard = Heard()
        let (board, b) = desk("board", heard), (deep, d) = desk("deep", heard), outer = UUID()
        board.attach(to: router, b, place: outer)
        _ = router.take(KeyInput(KeyStroke("?")), typing: false)
        deep.attach(to: router, d, kind: .modal, inside: [outer])
        #expect(board.cover == .other && deep.cover == .other && router.presenting === board)
        _ = router.take(KeyInput(KeyStroke("j")), typing: false)
        #expect(heard.ran.isEmpty && board.sheet?.cursor == 1)
        _ = router.take(KeyInput(KeyStroke(.escape)), typing: false)
        _ = router.take(a, typing: false)
        #expect(heard.ran == ["deep start"])
    }

    @Test func nothingIsHeardWhileTyping() {
        let router = KeyRouter(), heard = Heard()
        let (board, b) = desk("board", heard)
        board.attach(to: router, b)
        for key in [a, KeyInput(KeyStroke(.return)), KeyInput(KeyStroke(.delete)), KeyInput(KeyStroke(.escape)), KeyInput(KeyStroke("?"))] {
            #expect(!router.take(key, typing: true))
        }
        #expect(heard.ran.isEmpty && router.presenting == nil)
    }

    /// The desk's new view came before its old one left.
    @Test func aStaleDetachLetsGoOfNothing() {
        let router = KeyRouter(), heard = Heard()
        let (board, b) = desk("board", heard)
        let old = board.attach(to: router, b)
        let new = board.attach(to: router, b)
        board.detach(old)
        #expect(board.hears && router.take(a, typing: false))
        #expect(heard.ran == ["board start"], "its closures are the new view's still")
        board.adopt(KeySource(), from: UUID())
        #expect(router.take(a, typing: false), "a draw of a view that isn't the one attached")
        board.detach(new); board.detach(new)
        #expect(!board.hears && !router.take(a, typing: false))
    }

    @Test func theKeysAreTakenBackWhenWhatHadThemGoes() {
        let router = KeyRouter(), heard = Heard()
        var claims = 0
        router.host(ObjectIdentifier(router), window: { nil }, claim: { _ in claims += 1 })
        let (board, b) = desk("board", heard), (ticket, t) = desk("ticket", heard)
        board.attach(to: router, b)
        func claimed(_ change: () -> Void) -> Bool { let before = claims; change(); return claims > before }
        #expect(claimed { _ = router.take(KeyInput(KeyStroke("?")), typing: false) }, "the sheet has no field")
        #expect(!claimed { _ = router.take(KeyInput(KeyStroke("/")), typing: false) }, "its search has")
        #expect(claimed { board.sheetTake(KeyInput(KeyStroke(.escape))) }, "the search let go")
        #expect(claimed { board.close() })
        var token: KeyRouter.Token?
        #expect(claimed { token = ticket.attach(to: router, t, kind: .modal) })
        #expect(claimed { token.map(ticket.detach) }, "what it covered is uncovered")
        #expect(claimed { router.refocus() })
        for key in ["?", "/"] { _ = router.take(KeyInput(KeyStroke(Character(key))), typing: false) }
        #expect(!claimed { router.refocus() }, "the search's field keeps the cursor")
    }

    @Test func aNoticeIsHeardAndTheNextPressLetsItGo() {
        let router = KeyRouter(), heard = Heard()
        var said: [String] = []
        router.announce = { said.append($0) }
        let (board, b) = desk("board", heard)
        board.attach(to: router, b)
        _ = router.take(KeyInput(KeyStroke("X")), typing: false)
        #expect(router.notice == "nothing is running" && said == ["nothing is running"])
        _ = router.take(KeyInput(KeyStroke("j")), typing: false)
        #expect(router.notice == nil && said.count == 1)
    }
}
