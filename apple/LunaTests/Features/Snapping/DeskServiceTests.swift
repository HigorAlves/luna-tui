import Testing
import Foundation
import CoreGraphics
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// Desks, live: saved from the windows on screen into the store, put back
/// through the one apply path — opening the apps a desk asks for and
/// waiting for their first window — and offered in Up next when the
/// displays they were saved on connect again. Everything is injected: the
/// window list, the screens, the apply path, the app opener, the sleep and
/// the clock; the store is in memory.
@MainActor
@Suite(.serialized)
struct DeskServiceTests {

    // A laptop with a studio display to its right, raised: y-down, like the
    // window server.
    private let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     usable: CGRect(x: 0, y: 25, width: 1512, height: 944),
                                     name: "Built-in Retina Display")
    private let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                    usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400),
                                    name: "Studio Display")

    private let xcode = "com.apple.dt.Xcode", terminal = "com.apple.Terminal", safari = "com.apple.Safari"

    private func w(_ id: CGWindowID, pid: pid_t, _ bundle: String, _ name: String, _ bounds: CGRect) -> CandidateWindow {
        CandidateWindow(pid: pid, windowID: id, bundleId: bundle, ownerName: name, bounds: bounds, layer: 0)
    }

    /// The Coding desk as it is set out: Xcode on the laptop's left two
    /// thirds, Terminal on its right third, Safari filling the studio.
    private var coding: [CandidateWindow] {
        [w(100, pid: 10, xcode, "Xcode", CGRect(x: 0, y: 25, width: 1008, height: 944)),
         w(200, pid: 20, terminal, "Terminal", CGRect(x: 1008, y: 25, width: 504, height: 944)),
         w(300, pid: 30, safari, "Safari", CGRect(x: 1512, y: -433, width: 2560, height: 1400))]
    }

    /// The same windows, moved about since.
    private var messy: [CandidateWindow] {
        [w(300, pid: 30, safari, "Safari", CGRect(x: 100, y: 100, width: 900, height: 700)),
         w(100, pid: 10, xcode, "Xcode", CGRect(x: 200, y: 150, width: 800, height: 600)),
         w(200, pid: 20, terminal, "Terminal", CGRect(x: 300, y: 200, width: 600, height: 400))]
    }

    private struct Rig {
        let service: DeskService
        let store: LunaStore
        let windows: Box<[CandidateWindow]>
        let screens: Box<[DeskScreen]>
        let moves: Box<[(DraggedWindow, CGRect)]>
        let opened: Box<[String]>
        let slept: Box<[Duration]>
        let clock: Box<Date>
    }

    private func rig(_ windows: [CandidateWindow]? = nil, screens: [DeskScreen]? = nil,
                     refuses: Set<CGWindowID> = [],
                     onSleep: @escaping @MainActor (Int, Box<[CandidateWindow]>) -> Void = { _, _ in }) throws -> Rig {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let listed = Box(windows ?? coding)
        let shown = Box(screens ?? [builtIn, studio])
        let moves = Box<[(DraggedWindow, CGRect)]>([])
        let opened = Box<[String]>([])
        let slept = Box<[Duration]>([])
        let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))
        let service = DeskService(
            context: { store.mainContext },
            windows: { listed.value },
            screens: { shown.value },
            apply: { rect, window in
                if let id = window.windowID, refuses.contains(id) { return .refused("refused") }
                moves.value.append((window, rect))
                return .applied(.init(rect: rect, frame: nil, screen: nil))
            },
            open: { bundle in
                opened.value.append(bundle)
                return true
            },
            sleep: { duration in
                slept.value.append(duration)
                onSleep(slept.value.count, listed)
            },
            now: { clock.value })
        return Rig(service: service, store: store, windows: listed, screens: shown, moves: moves,
                   opened: opened, slept: slept, clock: clock)
    }

    // MARK: - Saving

    @Test func aSavedDeskKeepsEveryWindowsAppAndPlaceAndNoTitle() throws {
        let r = try rig()
        let saved = try #require(r.service.save(name: "Coding", slot: 1))

        let records = try r.store.mainContext.fetch(FetchDescriptor<DeskRecord>())
        #expect(records.count == 1)
        let desk = try #require(records.first)
        #expect(desk.id == saved.id)
        #expect(desk.name == "Coding" && desk.slot == 1)
        #expect(desk.displayShape == "1512x982@0,0|2560x1440@1512,-458")
        let windows = (desk.windows ?? []).sorted { $0.appName < $1.appName }
        #expect(windows.map(\.appName) == ["Safari", "Terminal", "Xcode"])
        #expect(windows.map(\.bundleId) == [safari, terminal, xcode])
        #expect(windows.map(\.displayIndex) == [1, 0, 0])

        // Owners and frames only: no field a window's title could be kept in.
        let fields = Schema([DeskRecord.self, DeskWindowRecord.self]).entities.flatMap { $0.attributes.map(\.name) }
        #expect(!fields.isEmpty)
        #expect(!fields.contains { $0.lowercased().contains("title") })
        // Nor a window number: it means nothing after a relaunch, and
        // lives only in what focus holds in memory.
        #expect(!fields.contains { $0.lowercased().contains("windowid") || $0.lowercased() == "number" })
    }

    @Test func aDeskIsSummedUpForTheListsThatShowIt() throws {
        let r = try rig()
        r.service.save(name: "Coding", slot: 1)
        let summary = try #require(r.service.desks.first)
        #expect(summary.name == "Coding")
        #expect(summary.slot == 1)
        #expect(summary.windowCount == 3)
        // Left to right on the first display, then the second.
        #expect(summary.apps == ["Xcode", "Terminal", "Safari"])
        // Each tile names its app, so its colour is the app's, not its place.
        #expect(summary.displays == [
            [.init(rect: CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1), app: xcode),
             .init(rect: CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1), app: terminal)],
            [.init(rect: CGRect(x: 0, y: 0, width: 1, height: 1), app: safari)],
        ])
    }

    /// Safari is first in one desk and last in another, and the same app in both.
    @Test func anAppsTileIsTheSameAppInEveryDesk() throws {
        let r = try rig()
        r.service.save(name: "Coding", slot: 1)
        r.windows.value = [w(300, pid: 30, safari, "Safari", CGRect(x: 0, y: 25, width: 756, height: 944)),
                           w(100, pid: 10, xcode, "Xcode", CGRect(x: 756, y: 25, width: 756, height: 944))]
        r.service.save(name: "Review", slot: 2)
        let tiles = r.service.desks.map { $0.displays.flatMap { $0 } }
        #expect(tiles[0].last?.app == safari)
        #expect(tiles[1].first?.app == safari)
    }

    @Test func desksAreListedByTheirKeyThenByName() throws {
        let r = try rig()
        r.service.save(name: "Review", slot: 0)
        r.service.save(name: "Coding", slot: 2)
        r.service.save(name: "Call", slot: 1)
        r.service.save(name: "Admin", slot: 0)
        #expect(r.service.desks.map(\.name) == ["Call", "Coding", "Admin", "Review"])
        #expect(r.service.desks.map(\.slot) == [1, 2, 0, 0])
    }

    @Test func aKeyPutsBackOneDeskSoSavingOnATakenKeyFreesIt() throws {
        let r = try rig()
        r.service.save(name: "Old", slot: 1)
        r.service.save(name: "New", slot: 1)
        #expect(r.service.desks.map(\.name) == ["New", "Old"])
        #expect(r.service.desks.map(\.slot) == [1, 0])
    }

    /// ⌘S in the palette: no name asked, the next free key.
    @Test func savingWithoutANameTakesTheNextFreeKey() throws {
        let r = try rig()
        #expect(r.service.saveNext()?.name == "Desk 1")
        r.service.save(name: "Coding", slot: 3)
        #expect(r.service.saveNext()?.name == "Desk 2")
        #expect(r.service.saveNext()?.slot == 4)
        #expect(r.service.desks.map(\.slot) == [1, 2, 3, 4])
    }

    @Test func withEveryKeyTakenANewDeskHasNone() throws {
        let r = try rig()
        for _ in 1...9 { r.service.saveNext() }
        let tenth = try #require(r.service.saveNext())
        #expect(tenth.slot == 0)
        #expect(tenth.name == "Desk 10")
    }

    /// Two Macs each saved a desk on key 2 and iCloud brought both together:
    /// the newest keeps the key, the other is kept with none — on every Mac
    /// alike, so they agree.
    @Test func twoDesksOnOneKeyAfterASyncLeaveItToTheNewest() throws {
        let r = try rig()
        let coding = try #require(r.service.save(name: "Coding", slot: 2))
        let context = r.store.mainContext
        context.insert(DeskRecord(name: "Review", slot: 2, createdAt: r.clock.value.addingTimeInterval(60)))
        context.insert(DeskRecord(name: "Older", slot: 2, createdAt: r.clock.value.addingTimeInterval(-60)))
        try context.save()

        r.service.reload()
        #expect(r.service.desks.map(\.name) == ["Review", "Coding", "Older"])
        #expect(r.service.desks.map(\.slot) == [2, 0, 0])
        let stored = try context.fetch(FetchDescriptor<DeskRecord>())
        #expect(stored.first { $0.id == coding.id }?.slot == 0, "written, so iCloud carries it to the other Mac")
        #expect(!context.hasChanges)
        #expect(r.service.startPutBack(slot: 2) != nil)
    }

    @Test func aDeskIsRenamedRekeyedAndDeleted() throws {
        let r = try rig()
        let a = try #require(r.service.save(name: "Coding", slot: 1))
        let b = try #require(r.service.save(name: "Call", slot: 2))
        r.service.rename(a.id, to: "Deep work")
        #expect(r.service.desks.map(\.name) == ["Deep work", "Call"])
        r.service.setSlot(b.id, 1)
        #expect(r.service.desks.map(\.name) == ["Call", "Deep work"])
        #expect(r.service.desks.map(\.slot) == [1, 0], "the key moved, so the other desk lost it")
        r.service.delete(b.id)
        #expect(r.service.desks.map(\.name) == ["Deep work"])
        #expect(try r.store.mainContext.fetchCount(FetchDescriptor<DeskWindowRecord>()) == 3, "its windows went with it")
    }

    // MARK: - Putting back

    @Test func puttingADeskBackMovesEveryWindowWhereItWas() async throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.windows.value = messy

        let result = try #require(await r.service.putBack(desk.id))
        #expect(result == DeskService.PutBackResult(placed: 3, unplaced: []))
        let moved = Dictionary(uniqueKeysWithValues: r.moves.value.map { ($0.0.windowID ?? 0, $0.1) })
        #expect(moved == [100: CGRect(x: 0, y: 25, width: 1008, height: 944),
                          200: CGRect(x: 1008, y: 25, width: 504, height: 944),
                          300: CGRect(x: 1512, y: -433, width: 2560, height: 1400)])
        // Each window is found where it is now, by its app and number.
        #expect(r.moves.value.first { $0.0.windowID == 300 }?.0
                == DraggedWindow(id: 30, frame: CGRect(x: 100, y: 100, width: 900, height: 700), windowID: 300))
        #expect(r.opened.value.isEmpty)
    }

    /// A big desk moves one window a turn: between two the main actor is
    /// let go, so the island keeps drawing while it is put back — in the
    /// desk's order, through the one apply path.
    @Test func aPutBackLetsTheIslandBreatheBetweenWindows() async throws {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let listed = Box(coding)
        let log = Box<[String]>([])
        let service = DeskService(
            context: { store.mainContext }, windows: { listed.value }, screens: { [builtIn, studio] },
            apply: { rect, window in
                log.value.append("move \(window.windowID ?? 0)")
                return .applied(.init(rect: rect, frame: nil, screen: nil))
            },
            pause: { log.value.append("pause") })
        let desk = try #require(service.save(name: "Coding", slot: 1))
        listed.value = messy

        let result = try #require(await service.putBack(desk.id))
        #expect(result.placed == 3)
        #expect(log.value == ["move 100", "pause", "move 200", "pause", "move 300"])
    }

    /// Each window a put-back placed is told on, where it landed: what app
    /// rules hear, so a rule does not move it from where the desk put it.
    @Test func eachWindowPlacedIsToldOnWhereItLanded() async throws {
        let r = try rig(refuses: [200])
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.windows.value = messy
        let told = Box<[(CGWindowID, String?, CGRect)]>([])
        r.service.onPlaced = { window, landed in told.value.append((window.windowID, window.bundleId, landed)) }
        _ = await r.service.putBack(desk.id)
        #expect(told.value.map(\.0) == [100, 300], "Terminal would not move")
        #expect(told.value.map(\.1) == [xcode, safari])
        #expect(told.value.map(\.2) == [CGRect(x: 0, y: 25, width: 1008, height: 944),
                                       CGRect(x: 1512, y: -433, width: 2560, height: 1400)])
    }

    @Test func theWindowsItCouldNotPlaceAreReported() async throws {
        let r = try rig(refuses: [200])
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.windows.value = messy.filter { $0.bundleId != safari }

        let result = try #require(await r.service.putBack(desk.id))
        #expect(result.placed == 1)
        #expect(result.unplaced == ["Safari", "Terminal"], "Safari is not open, Terminal would not move")
        #expect(r.opened.value.isEmpty, "the desk does not ask for its apps to be opened")
    }

    @Test func aDeskThatSaysSoOpensItsMissingAppsAndWaitsForTheirWindows() async throws {
        let safariAgain = w(310, pid: 31, safari, "Safari", CGRect(x: 40, y: 40, width: 700, height: 500))
        let r = try rig(onSleep: { n, listed in
            // Safari's first window shows on the second check.
            if n == 2 { listed.value.append(safariAgain) }
        })
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOpenMissingApps(desk.id, true)
        r.windows.value = messy.filter { $0.bundleId != safari }

        let result = try #require(await r.service.putBack(desk.id))
        #expect(r.opened.value == [safari])
        #expect(r.slept.value == [.milliseconds(250), .milliseconds(250)])
        #expect(result == DeskService.PutBackResult(placed: 3, unplaced: []))
        #expect(r.moves.value.first { $0.0.windowID == 310 }?.1 == CGRect(x: 1512, y: -433, width: 2560, height: 1400))
    }

    @Test func anAppThatShowsNoWindowIsWaitedForFiveSecondsAtMost() async throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOpenMissingApps(desk.id, true)
        r.windows.value = messy.filter { $0.bundleId != safari }

        let result = try #require(await r.service.putBack(desk.id))
        #expect(r.slept.value.reduce(.zero, +) == .seconds(5))
        #expect(result == DeskService.PutBackResult(placed: 2, unplaced: ["Safari"]))
    }

    @Test func aKeyPutsBackTheDeskInItsSlotAndAnEmptySlotDoesNothing() async throws {
        let r = try rig()
        r.service.save(name: "Call", slot: 0)
        r.service.save(name: "Coding", slot: 3)
        r.windows.value = messy

        #expect(r.service.startPutBack(slot: 2) == nil)
        #expect(r.service.startPutBack(slot: 1) == nil, "the first desk listed has no key")
        let task = try #require(r.service.startPutBack(slot: 3))
        #expect(await task.value?.placed == 3)
        #expect(r.moves.value.count == 3)
    }

    // MARK: - Offers

    @Test func whenItsDisplaysConnectAgainADeskIsOfferedAndNothingMoves() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)

        r.screens.value = [builtIn]
        r.service.screensChanged()
        #expect(r.service.offer == nil)

        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == .connected(desk: desk.id, name: "Coding", display: "Studio Display"))
        #expect(r.moves.value.isEmpty, "an offer moves nothing until it is taken")
    }

    @Test func aDeskThatDoesNotAskIsNotOffered() throws {
        let r = try rig()
        r.service.save(name: "Coding", slot: 1)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == nil)
    }

    /// macOS says the screens changed several times for one plug; only a
    /// new arrangement is news.
    @Test func theSameDisplaysAgainAreNotOfferedAgain() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        r.service.dismissOffer()
        #expect(r.service.offer == nil)
        r.service.screensChanged()
        #expect(r.service.offer == nil)
    }

    @Test func anOfferGoesAfterTenMinutes() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        r.clock.value.addTimeInterval(9 * 60 + 59)
        #expect(r.service.offer != nil)
        r.clock.value.addTimeInterval(1)
        #expect(r.service.offer == nil)
    }

    @Test func anOfferGoesWhenTheDeskIsPutBack() async throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        r.windows.value = messy
        _ = await r.service.putBack(desk.id)
        #expect(r.service.offer == nil)
        #expect(r.moves.value.count == 3)
    }

    @Test func displaysWithNoDeskForThemTakeAnOfferAway() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        r.screens.value = [builtIn]
        r.service.screensChanged()
        #expect(r.service.offer == nil, "the Studio Display is gone again")
    }

    /// The studio at another resolution: the same displays, another shape.
    private var studioScaled: DeskScreen {
        DeskScreen(frame: CGRect(x: 1512, y: -458, width: 3008, height: 1692),
                   usable: CGRect(x: 1512, y: -433, width: 3008, height: 1652), name: "Studio Display")
    }

    /// No display connected — a resolution or an arrangement changed back
    /// to a desk's shape — and Up next says nothing about one connecting.
    @Test func aResolutionChangedBackIsNoDisplayConnecting() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn, studioScaled]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == nil)
    }

    /// Plugged in, then offered and dismissed: the resolution going away
    /// and back later is not the display connecting again.
    @Test func aDisplayConnectingIsOfferedOnce() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer != nil)
        r.service.dismissOffer()
        r.clock.value.addTimeInterval(5)
        r.screens.value = [builtIn, studioScaled]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == nil)
    }

    /// macOS may first put a display it has just connected somewhere else,
    /// then where it was: the desk is offered once it settles on its shape.
    @Test func aDisplayThatSettlesIntoTheDesksArrangementIsOffered() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        let parked = DeskScreen(frame: studio.frame.offsetBy(dx: 0, dy: 458), usable: studio.usable.offsetBy(dx: 0, dy: 458),
                                name: "Studio Display")
        r.screens.value = [builtIn, parked]
        r.service.screensChanged()
        #expect(r.service.offer == nil)
        r.clock.value.addTimeInterval(1)
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == .connected(desk: desk.id, name: "Coding", display: "Studio Display"))
    }

    /// A display that connected a minute ago is old news: its resolution
    /// changed to a desk's shape now offers nothing.
    @Test func aDisplayThatConnectedLongAgoIsNotNews() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studioScaled]
        r.service.screensChanged()
        r.clock.value.addTimeInterval(60)
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == nil)
    }

    /// Unplugging the studio leaves the laptop's own shape, and a desk for
    /// it: nothing connected, so nothing is said to have.
    @Test func aDisplayGoingIsNoneConnecting() throws {
        let r = try rig(screens: [builtIn])
        let desk = try #require(r.service.save(name: "Laptop", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        r.screens.value = [builtIn]
        r.service.screensChanged()
        #expect(r.service.offer == nil)
    }

    // MARK: - The windows as they were before focus

    @Test func afterFocusTheWindowsAsTheyWereAreOfferedAndPutBackOnlyWhenTaken() async throws {
        let r = try rig()
        let before = r.service.capture()
        r.windows.value = messy
        r.service.offerRestore(before)
        #expect(r.service.offer == .restoreBeforeFocus)
        #expect(r.moves.value.isEmpty, "an offer moves nothing until it is taken")

        let task = try #require(r.service.startRestore())
        #expect(await task.value == DeskService.PutBackResult(placed: 3, unplaced: []))
        let moved = Dictionary(uniqueKeysWithValues: r.moves.value.map { ($0.0.windowID ?? 0, $0.1) })
        #expect(moved == [100: CGRect(x: 0, y: 25, width: 1008, height: 944),
                          200: CGRect(x: 1008, y: 25, width: 504, height: 944),
                          300: CGRect(x: 1512, y: -433, width: 2560, height: 1400)])
        #expect(r.service.offer == nil, "taken")
        #expect(r.service.startRestore() == nil, "and taken once")
        #expect(r.opened.value.isEmpty, "an app quit since is not opened again")
    }

    @Test func notNowLetsTheWindowsBeforeFocusGo() throws {
        let r = try rig()
        r.service.offerRestore(r.service.capture())
        r.service.dismissOffer()
        #expect(r.service.offer == nil)
        #expect(r.service.startRestore() == nil)
        #expect(r.moves.value.isEmpty)
    }

    @Test func theWindowsBeforeFocusAreOfferedForTenMinutes() throws {
        let r = try rig()
        r.service.offerRestore(r.service.capture())
        r.clock.value.addTimeInterval(10 * 60)
        #expect(r.service.offer == nil)
        #expect(r.service.startRestore() == nil)
    }

    /// Focus starting again with the offer still up: what it would put back
    /// is the windows before the last focus, the ones to keep.
    @Test func aNewFocusTakesTheOfferBackWithItsWindows() throws {
        let r = try rig()
        let before = r.service.capture()
        r.service.offerRestore(before)
        #expect(r.service.takeRestore() == before)
        #expect(r.service.offer == nil)
        #expect(r.service.takeRestore() == nil)
    }

    /// That offer holds the only copy of the windows before focus: a display
    /// unplugged, or plugged in again with a desk for it, leaves it standing.
    @Test func displayChangesLeaveTheWindowsBeforeFocusOffered() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.service.offerRestore(r.service.capture())

        r.screens.value = [builtIn]
        r.service.screensChanged()
        #expect(r.service.offer == .restoreBeforeFocus, "a display gone takes nothing")
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.offer == .restoreBeforeFocus, "the desk's displays back: no desk offer over it")
        #expect(r.service.startRestore() != nil, "and the windows are still there to put back")
    }

    @Test func aDeskOfferIsNotTheWindowsBeforeFocus() throws {
        let r = try rig()
        let desk = try #require(r.service.save(name: "Coding", slot: 1))
        r.service.setOfferOnConnect(desk.id, true)
        r.screens.value = [builtIn]
        r.service.screensChanged()
        r.screens.value = [builtIn, studio]
        r.service.screensChanged()
        #expect(r.service.takeRestore() == nil)
        #expect(r.service.startRestore() == nil)
        #expect(r.service.offer == .connected(desk: desk.id, name: "Coding", display: "Studio Display"))
    }
    // MARK: - A saved desk's windows

    @Test func aSavedDesksSnapshotIsItsWindows() throws {
        let r = try rig()
        let saved = try #require(r.service.save(name: "Writing", slot: 1))
        let snapshot = try #require(r.service.snapshot(of: saved.id))
        #expect(snapshot.windows.count == r.windows.value.count)
        #expect(Set(snapshot.windows.map(\.appName)) == ["Xcode", "Terminal", "Safari"])
        #expect(r.service.snapshot(of: UUID()) == nil)
    }
}
