import Foundation
import Testing
@testable import Luna
@testable import BuddyEngine

/// The one page a screen of the Harness's becomes when the Harness can't be used: when it shows, and what it says.
struct HarnessUnavailableTests {
    typealias H = HarnessUnavailable

    private func facts(setUp: Bool = true, _ connection: H.Connection, problem: H.Problem? = nil, screen: String? = nil) -> H.Facts {
        H.Facts(isSetUp: setUp, connection: connection, problem: problem, screenProblem: screen, address: "127.0.0.1:4318")
    }

    // MARK: When it shows

    @Test func nothingSetUpIsAlwaysThePage() {
        #expect(H.reason(facts(setUp: false, .off)) == .notSetUp)
        #expect(H.reason(facts(setUp: false, .live)) == .notSetUp)
    }

    @Test func aWorkingHarnessShowsTheScreen() {
        #expect(H.reason(facts(.live)) == nil)
        // The first connect, with nothing failed yet, keeps what was read on screen.
        #expect(H.reason(facts(.connecting)) == nil)
        // Asleep: nothing runs, nothing failed.
        #expect(H.reason(facts(.off)) == nil)
    }

    @Test func aDownHarnessIsWordedByWhatCameBack() {
        #expect(H.reason(facts(.down, problem: .unreachable("The Harness isn't running at 127.0.0.1:4318."))) == .offline)
        #expect(H.reason(facts(.down, problem: .other("The Harness answered something Luna can't read (x)."))) == .offline)
        #expect(H.reason(facts(.down, problem: .tokenRefused("The Harness refused Luna's token."))) == .tokenRefused)
        #expect(H.reason(facts(.down, problem: .noToken("Luna has no token for the Harness at h."))) == .noToken)
        #expect(H.reason(facts(.down, problem: .badAddress("Another host must be https."))) == .badAddress)
        // Down with no word kept: offline.
        #expect(H.reason(facts(.down)) == .offline)
    }

    @Test func connectingAgainAfterAFailureKeepsThePage() {
        #expect(H.reason(facts(.connecting, problem: .unreachable("x"))) == .trying)
    }

    @Test func onlyTheScreensOwnReadFailingIsUnread() {
        #expect(H.reason(facts(.live, screen: "The board couldn't be read.")) == .unread)
        // A screen down on its own while the connection is off (the test host's, or a domain told before the rest) still says so.
        #expect(H.reason(facts(.off, screen: "The board couldn't be read.")) == .unread)
        // The connection's reason wins over the screen's.
        #expect(H.reason(facts(.down, problem: .unreachable("x"), screen: "The board couldn't be read.")) == .offline)
        #expect(H.reason(facts(setUp: false, .off, screen: "No Harness is set up.")) == .notSetUp)
        // While first connecting, the board's "Luna is reading the Harness." is no failure.
        #expect(H.reason(facts(.connecting, screen: "Luna is reading the Harness.")) == nil)
    }

    // MARK: What it says

    private let board = H.Subject(name: "The board")
    private let pulls = H.Subject(name: "Pull requests", plural: true)

    @Test func offlineNamesTheScreenAndOffersTryAgain() {
        let f = facts(.down, problem: .unreachable("The Harness isn't running at 127.0.0.1:4318."))
        let page = H.page(.offline, subject: board, facts: f)
        #expect(page.code == "HARNESS OFFLINE")
        #expect(page.title == "The board isn't available right now")
        #expect(page.primary == .tryAgain && page.secondary == .openSettings("Open Settings → Harness"))
        #expect(page.buddy == .sleeping)
        #expect(page.details.contains(H.Detail(label: "Address", value: "127.0.0.1:4318")))
        #expect(page.details.contains(H.Detail(label: "What came back", value: "The Harness isn't running at 127.0.0.1:4318.")))
        #expect(H.page(.offline, subject: pulls, facts: f).title == "Pull requests aren't available right now")
    }

    @Test func refusalsSendYouToSettingsWithTheHarnesssWords() {
        let token = H.page(.tokenRefused, subject: board, facts: facts(.down, problem: .tokenRefused("The Harness refused Luna's token.")))
        #expect(token.code == "TOKEN REFUSED" && token.primary == .openSettings("Replace the token") && token.secondary == .tryAgain)
        #expect(token.buddy == .error)
        let address = H.page(.badAddress, subject: board, facts: facts(.down, problem: .badAddress("Another host must be https.")))
        #expect(address.code == "ADDRESS CAN'T BE USED" && address.line == "Another host must be https.")
        #expect(address.primary == .openSettings("Fix the address"))
        let none = H.page(.noToken, subject: board, facts: facts(.down, problem: .noToken("Luna has no token for the Harness at h.")))
        #expect(none.code == "NO TOKEN" && none.line == "Luna has no token for the Harness at h.")
    }

    @Test func tryingIsBusyAndSearching() {
        let page = H.page(.trying, subject: board, facts: facts(.connecting, problem: .unreachable("x")))
        #expect(page.code == "TRYING AGAIN" && page.primary == .trying && page.buddy == .searching)
        #expect(page.title == "The board isn't available right now")
    }

    @Test func unreadSaysTheScreensOwnWords() {
        let page = H.page(.unread, subject: board, facts: facts(.live, screen: "The board couldn't be read: 500."))
        #expect(page.code == "COULDN'T READ" && page.title == "Luna couldn't read the board")
        #expect(page.line == "The board couldn't be read: 500." && page.primary == .tryAgain)
    }

    @Test func notSetUpIsTheConnectPage() {
        let page = H.page(.notSetUp, subject: board, facts: facts(setUp: false, .off))
        #expect(page.code == "NO HARNESS YET" && page.title == "Connect a Harness to use the board")
        #expect(page.primary == .connect && page.secondary == nil && page.details.isEmpty)
        #expect(page.steps.count == 3 && page.buddy == .idle)
        #expect(H.page(.notSetUp, subject: pulls, facts: facts(setUp: false, .off)).line.hasPrefix("Pull requests are the Harness's."))
    }

    @Test func aNameKeepsItsCapitalMidSentence() {
        let off = facts(setUp: false, .off)
        #expect(H.page(.notSetUp, subject: .init(name: "Slack"), facts: off).title == "Connect a Harness to use Slack")
        #expect(H.page(.notSetUp, subject: .init(name: "Today"), facts: off).title == "Connect a Harness to use Today")
        #expect(H.page(.notSetUp, subject: .init(name: "Harness mode"), facts: off).title == "Connect a Harness to use Harness mode")
        #expect(H.page(.notSetUp, subject: .init(name: "The Inbox"), facts: off).title == "Connect a Harness to use the Inbox")
        #expect(H.page(.notSetUp, subject: pulls, facts: off).title == "Connect a Harness to use pull requests")
    }

    @Test func everyPageSaysWhatWorksWithoutIt() {
        for reason in [H.Reason.notSetUp, .offline, .tokenRefused, .noToken, .badAddress, .trying, .unread] {
            #expect(H.page(reason, subject: board, facts: facts(.down)).footer == "Focus, the calendar and sessions on this Mac work without it.")
        }
    }
}
