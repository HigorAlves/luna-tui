import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The window server's list, read for its owners and nothing else.
///
/// Desks, Fill the rest, parking and app rules all start from this list, and
/// none of them may learn what a window is called: a title can be a mail's
/// subject or a document's name. These tests feed rows that carry a title and
/// check it never gets past the first read.
@MainActor
@Suite
struct WindowLookupTests {

    private static let title = "Q3 layoffs — draft.pages"

    private func row(pid: pid_t = 7, number: CGWindowID = 31, owner: String = "Pages", layer: Int = 0,
                     bounds: CGRect = CGRect(x: 100, y: 60, width: 800, height: 600)) -> [String: Any] {
        [
            kCGWindowBounds as String: ["X": bounds.minX, "Y": bounds.minY, "Width": bounds.width, "Height": bounds.height],
            kCGWindowOwnerPID as String: pid,
            kCGWindowNumber as String: number,
            kCGWindowOwnerName as String: owner,
            kCGWindowLayer as String: layer,
            kCGWindowName as String: Self.title,
        ]
    }

    // MARK: - One row

    @Test func aRowGivesItsOwnersNameAndLayer() throws {
        let listed = try #require(ListedWindow(info: row(owner: "Safari", layer: 0)))
        #expect(listed == ListedWindow(bounds: CGRect(x: 100, y: 60, width: 800, height: 600), pid: 7, number: 31,
                                       ownerName: "Safari", layer: 0))
        #expect(ListedWindow(info: row(owner: "Dock", layer: 20))?.layer == 20)
    }

    /// The row has a title; the struct has nowhere to keep it.
    @Test func aWindowsTitleNeverLeavesTheRow() throws {
        let listed = try #require(ListedWindow(info: row()))
        let fields = Mirror(reflecting: listed).children
        #expect(Set(fields.compactMap(\.label)) == ["bounds", "pid", "number", "ownerName", "layer"])
        #expect(!fields.contains { ($0.value as? String) == Self.title })
    }

    @Test func theListIsNeverAskedForATitle() throws {
        for file in ["Luna/Features/Snapping/Live/DesktopSpace.swift", "Luna/Features/Snapping/Live/WindowLookup.swift"] {
            let source = try String(contentsOfFile: "\(repoRoot)/\(file)", encoding: .utf8)
            #expect(!source.contains("kCGWindowName"), "\(file) reads window titles")
        }
        // Luna Actions name a window by its app: none of them learns a title,
        // from the window list or from Accessibility. Every file in their two
        // folders, so a new one is scanned without being listed.
        let actions = try ["Luna/Features/Actions/Live", "Luna/Features/Actions/Logic", "Luna/Features/Actions/Island"].flatMap { folder in
            try FileManager.default.contentsOfDirectory(atPath: "\(repoRoot)/\(folder)")
                .filter { $0.hasSuffix(".swift") }.sorted().map { "\(folder)/\($0)" }
        }
        #expect(actions.contains("Luna/Features/Actions/Live/ClaudeRequestModel.swift")
                && actions.contains("Luna/Features/Actions/Island/AskIslandView.swift"), "both folders are read")
        for file in actions + ["Luna/Features/Snapping/Live/PlanFootprints.swift"] {
            let source = try String(contentsOfFile: "\(repoRoot)/\(file)", encoding: .utf8)
            #expect(!source.contains("kCGWindowName"), "\(file) reads window titles")
            #expect(!source.contains("AccessibilityBridge.title("), "\(file) asks a window its title")
        }
    }

    // MARK: - The windows on screen

    private static let luna: pid_t = 1

    private func owners(_ known: [pid_t: WindowLookup.Owner]) -> (pid_t) -> WindowLookup.Owner? {
        { known[$0] }
    }

    @Test func onlyOrdinaryWindowsOfRegularAppsOtherThanLunaAreOnScreen() throws {
        let rows = [
            row(pid: 7, number: 70, owner: "Safari"),
            row(pid: 8, number: 80, owner: "Menu Extra", layer: 25),          // a menu bar extra
            row(pid: Self.luna, number: 10, owner: "Luna"),                  // the island
            row(pid: 9, number: 90, owner: "Helper"),                        // an agent app
            row(pid: 6, number: 60, owner: "Gone"),                          // quit since the list was copied
            row(pid: 5, number: 50, owner: "Terminal"),
        ].compactMap(ListedWindow.init(info:))
        let known: [pid_t: WindowLookup.Owner] = [
            7: .init(bundleId: "com.apple.Safari", isRegularApp: true),
            8: .init(bundleId: "com.example.extra", isRegularApp: true),
            Self.luna: .init(bundleId: "dev.higoralves.Luna", isRegularApp: true),
            9: .init(bundleId: "com.example.helper", isRegularApp: false),
            5: .init(bundleId: "com.apple.Terminal", isRegularApp: true),
        ]

        let windows = WindowLookup.onScreen(rows, ownPID: Self.luna, owner: owners(known))

        #expect(windows.map(\.windowID) == [70, 50], "front to back, as the window server lists them")
        #expect(windows.map(\.bundleId) == ["com.apple.Safari", "com.apple.Terminal"])
        #expect(windows.map(\.ownerName) == ["Safari", "Terminal"])
        #expect(windows.allSatisfy { $0.layer == 0 && $0.isRegularApp })
    }

    @Test func twoWindowsOfOneAppAskForItsOwnerOnce() {
        let rows = [row(pid: 7, number: 70), row(pid: 7, number: 71)].compactMap(ListedWindow.init(info:))
        var asked: [pid_t] = []
        let windows = WindowLookup.onScreen(rows, ownPID: Self.luna) { pid in
            asked.append(pid)
            return .init(bundleId: "com.apple.Pages", isRegularApp: true)
        }
        #expect(windows.map(\.windowID) == [70, 71])
        #expect(asked == [7])
    }

    @Test func theLookupReadsOnlyWhatIsOnScreen() {
        let options = Box<[CGWindowListOption]>([])
        let lookup = WindowLookup(
            rows: { option, _ in
                options.value.append(option)
                return AnySequence([self.row(pid: 7, number: 70, owner: "Safari")].compactMap(ListedWindow.init(info:)))
            },
            desktop: { DesktopSpace(screens: []) },
            owner: { _ in .init(bundleId: "com.apple.Safari", isRegularApp: true) },
            ownPID: Self.luna
        )
        #expect(lookup.onScreen().map(\.windowID) == [70])
        #expect(options.value == [[.optionOnScreenOnly, .excludeDesktopElements]])
    }

    // MARK: - The focused window's number

    /// Accessibility gives the focused window's frame and no number; the
    /// window server's list has the number, found by the app and the frame.
    @Test func theFocusedWindowIsNumberedByItsAppAndFrame() {
        let a = CGRect(x: 0, y: 38, width: 756, height: 944), b = CGRect(x: 756, y: 38, width: 756, height: 944)
        let rows = [row(pid: 8, number: 80, bounds: b), row(pid: 7, number: 70, bounds: a),
                    row(pid: 7, number: 71, bounds: b)].compactMap(ListedWindow.init(info:))
        #expect(WindowLookup.number(ofPID: 7, at: b.offsetBy(dx: 1, dy: -1), in: rows) == 71,
                "the app's own window at that frame, not another app's, within a point or two")
        #expect(WindowLookup.number(ofPID: 7, at: a, in: rows) == 70)
        #expect(WindowLookup.number(ofPID: 7, at: CGRect(x: 5, y: 5, width: 10, height: 10), in: rows) == nil)
    }

    // MARK: - As Fill and desks take it

    @Test func aListedWindowBecomesACandidateWithItsOwner() {
        let listed = ListedWindow(bounds: CGRect(x: 0, y: 38, width: 756, height: 944), pid: 7, number: 70,
                                  ownerName: "Safari", layer: 0)
        #expect(CandidateWindow(listed, bundleId: "com.apple.Safari", isRegularApp: true)
                == CandidateWindow(pid: 7, windowID: 70, bundleId: "com.apple.Safari", ownerName: "Safari",
                                   bounds: CGRect(x: 0, y: 38, width: 756, height: 944), layer: 0, isRegularApp: true))
    }

    private var repoRoot: String {
        // LunaTests/Services/WindowLookupTests.swift -> apple/
        LunaSources.appRoot
            .path
    }
}
