import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the snapping palette in its states to PNGs, for a person to
/// compare with the stage in the Snapping 2 plan. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/SnapPaletteSnapshot`.
///
/// Each palette is a model set out by hand, drawn in the open island as the
/// panel draws it: the black shape, the view where the island puts it, the
/// buddy on the rail. Luna's colour unless a render names another buddy:
/// `-ember`, `-sprout` and `-pixel` show the highlight following the buddy.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct SnapPaletteSnapshot {

    private func write(_ view: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        NSAppearance.current = NSAppearance(named: .darkAqua)
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).lunaEnvironment())
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// `id`'s highlight, as the island reads it from the theme.
    private func accent(_ id: BuddyID) -> SnapAccent { SnapAccent(BuddyTheme.of(id, overrides: [:])) }

    private func island(_ palette: SnapPaletteModel, failure: String? = nil, buddy: BuddyID = .luna) -> some View {
        let w = IslandConst.expandedWidth, h = IslandConst.read
        return ZStack(alignment: .topLeading) {
            IslandShape(width: w, height: h, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            SnapIslandView(palette: palette, accent: accent(buddy), failure: failure)
                .frame(width: w - 2 * SnapIslandView.origin.x, height: h - IslandContentView.chrome)
                .offset(x: SnapIslandView.origin.x, y: SnapIslandView.origin.y)
            rail(h)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
    }

    /// The buddy on the rail as the plan's stage draws it: `ImageRenderer`
    /// cannot draw the live canvas's Core Animation ring.
    private func rail(_ height: CGFloat) -> some View {
        let c = IslandConst.rail(height: height), d = IslandConst.railDiameter
        return RoundedRectangle(cornerRadius: d * 0.42, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: "#FFFAF5"), Color(hex: "#DDCCBF")],
                                 startPoint: .topTrailing, endPoint: .bottomLeading))
            .overlay(HStack(spacing: 4.5) {
                ForEach(0..<2, id: \.self) { _ in Capsule().fill(Color(hex: "#1A1412")).frame(width: 9, height: 13) }
            }.offset(y: -4))
            .frame(width: d, height: d)
            .position(c)
    }

    private let builtIn = "Built-in Retina Display"
    private let studio = "Studio Display"

    @Test func dragIdle() throws {
        try write(island(SnapPaletteModel(displayNames: [builtIn], windowDisplay: 0)), "snap-drag-idle")
    }

    /// Two thirds of a 14-inch MacBook Pro's 1512 × 944: 1008 × 944.
    @Test func dragHoveredZone() throws {
        let palette = SnapPaletteModel(hovered: .zone(card: 4, id: .leftTwoThirds, frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12)),
                                       displayNames: [builtIn], landingSize: CGSize(width: 1008, height: 944), windowDisplay: 0)
        try write(island(palette), "snap-drag-hovered")
        try write(island(palette, buddy: .ember), "snap-drag-hovered-ember")
        try write(island(palette, buddy: .sprout), "snap-drag-hovered-sprout")
    }

    /// ⇧ held: a sweep from cell (2, 1) to (6, 3), columns 4–13 and rows 2–7.
    @Test func gridWithASelection() throws {
        let palette = SnapPaletteModel(hovered: .grid(col: 6, row: 3), grid: true,
                                       gridSelection: GridFrame(col: 4, row: 2, cols: 10, rows: 6),
                                       displayNames: [builtIn], landingSize: CGSize(width: 630, height: 472), windowDisplay: 0)
        try write(island(palette), "snap-grid")
        try write(island(palette, buddy: .ember), "snap-grid-ember")
    }

    /// Rested on Studio Display: the zones land there.
    @Test func twoDisplays() throws {
        let palette = SnapPaletteModel(hovered: .zone(card: 5, id: .rightTwoThirds, frame: GridFrame(col: 8, row: 0, cols: 16, rows: 12)),
                                       targetDisplay: 1, displayNames: [builtIn, studio],
                                       landingSize: CGSize(width: 1707, height: 1415), windowDisplay: 0)
        try write(island(palette), "snap-two-displays")
    }

    /// The pointer resting on the other display's chip, not chosen yet.
    @Test func twoDisplaysResting() throws {
        let palette = SnapPaletteModel(hovered: .display(1), displayNames: [builtIn, studio], windowDisplay: 0)
        try write(island(palette), "snap-two-displays-resting")
        try write(island(palette, buddy: .sprout), "snap-two-displays-resting-sprout")
    }

    /// Asked for before Accessibility was granted: what is missing, where to grant it.
    @Test func permission() throws {
        try write(island(SnapPaletteModel(mode: .permission)), "snap-permission")
        try write(island(SnapPaletteModel(mode: .permission), buddy: .ember), "snap-permission-ember")
    }

    @Test func parking() throws {
        try write(island(SnapPaletteModel(hovered: .park, displayNames: [builtIn], windowDisplay: 0)), "snap-park")
        try write(island(SnapPaletteModel(hovered: .park, displayNames: [builtIn], windowDisplay: 0), buddy: .ember), "snap-park-ember")
    }

    /// ⌃⌥S, the quarters card's top right in focus.
    @Test func keyboardSizes() throws {
        var keys = SnapKeys.State()
        keys.focus = SnapKeys.Focus(card: 2, zone: 1)
        let palette = SnapPaletteModel(mode: .keyboard, hovered: .zone(card: 2, id: .topRight, frame: GridFrame(col: 12, row: 0, cols: 12, rows: 6)),
                                       displayNames: [builtIn], keys: keys,
                                       landingSize: CGSize(width: 756, height: 472), windowDisplay: 0)
        try write(island(palette), "snap-keyboard-sizes")
        try write(island(palette, buddy: .pixel), "snap-keyboard-sizes-pixel")
    }

    @Test func keyboardGrid() throws {
        var keys = SnapKeys.State()
        keys.grid = true
        let palette = SnapPaletteModel(mode: .keyboard, hovered: .grid(col: 4, row: 2), grid: true,
                                       gridSelection: GridFrame(col: 8, row: 4, cols: 2, rows: 2),
                                       displayNames: [builtIn], keys: keys,
                                       landingSize: CGSize(width: 126, height: 157), windowDisplay: 0)
        try write(island(palette), "snap-keyboard-grid")
        try write(island(palette, buddy: .sprout), "snap-keyboard-grid-sprout")
    }

    /// The apps' bundle IDs: what a saved desk's tile is coloured by.
    private let bundles = ["Xcode": "com.apple.dt.Xcode", "Terminal": "com.apple.Terminal", "Safari": "com.apple.Safari",
                           "Slack": "com.tinyspeck.slackmacgap", "Zoom": "us.zoom.xos", "Notes": "com.apple.Notes",
                           "Pages": "com.apple.iWork.Pages"]

    /// A desk as the Desks side lists it: each display's windows as shares
    /// of it, and whose — a place in `apps`, kept by its bundle ID.
    private func desk(_ name: String, slot: Int, _ apps: [String], _ displays: [[(CGRect, Int)]]) -> DeskSummary {
        DeskSummary(id: UUID(), name: name, slot: slot, apps: apps,
                    displays: displays.map { $0.map { DeskSummary.Tile(rect: $0.0, app: bundles[apps[$0.1]] ?? apps[$0.1]) } },
                    windowCount: displays.joined().count, displayShape: "", openMissingApps: false, offerOnConnect: false)
    }

    /// The plan's three desks and a fourth, unkeyed, below the fold.
    @Test func keyboardDesks() throws {
        var keys = SnapKeys.State()
        keys.side = .desks
        let desks = [
            desk("Coding", slot: 1, ["Xcode", "Terminal", "Safari"],
                 [[(CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1), 0), (CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1), 1)],
                  [(CGRect(x: 0, y: 0, width: 1, height: 1), 2)]]),
            desk("Review", slot: 2, ["Safari", "Xcode", "Slack"],
                 [[(CGRect(x: 0, y: 0, width: 0.5, height: 1), 0), (CGRect(x: 0.5, y: 0, width: 0.5, height: 1), 1)],
                  [(CGRect(x: 0.75, y: 0, width: 0.25, height: 1), 2)]]),
            desk("Call", slot: 3, ["Zoom", "Notes"],
                 [[(CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.8), 0)]]),
            desk("Writing", slot: 0, ["Pages"], [[(CGRect(x: 0, y: 0, width: 1, height: 1), 0)]]),
        ]
        let palette = SnapPaletteModel(mode: .keyboard, displayNames: [builtIn, studio],
                                       desks: desks, keys: keys, windowDisplay: 0)
        try write(island(palette), "snap-keyboard-desks")
        try write(island(palette, buddy: .ember), "snap-keyboard-desks-ember")
    }

    @Test func keyboardDesksEmpty() throws {
        var keys = SnapKeys.State()
        keys.side = .desks
        try write(island(SnapPaletteModel(mode: .keyboard, displayNames: [builtIn], keys: keys, windowDisplay: 0)),
                  "snap-keyboard-desks-empty")
    }

    /// The footprint's layer, as the panel shows it over a screen: for three
    /// buddies, over a dark window and a white one, where its rim earns its place.
    @Test(arguments: [BuddyID.luna, .ember, .pixel])
    func footprint(_ id: BuddyID) throws {
        let screen = CGRect(x: 40_000, y: 40_000, width: 600, height: 380), worn = accent(id)
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true },
                                      desktop: { DesktopSpace(screens: [.init(frame: screen, visibleFrame: screen)]) },
                                      accent: { worn })
        defer { footprint.show(nil) }
        footprint.show(CGRect(x: 40_000 + 20, y: 20, width: 360, height: 340))
        let layer = try #require(footprint.panel?.contentView?.layer)
        for (window, name) in [(NSColor(srgbRed: 0.08, green: 0.12, blue: 0.2, alpha: 1), "dark"), (NSColor.white, "light")] {
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 760, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep)).cgContext
            context.setFillColor(window.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 760))
            context.scaleBy(x: 2, y: 2)
            layer.render(in: context)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
            try png.write(to: dir.appendingPathComponent("snap-footprint-\(id)-\(name).png"))
        }
    }

    // MARK: - Fill the rest

    /// The glance island with Fill the rest in it, as the panel draws it.
    private func fillIsland(_ fill: FillController, buddy: BuddyID = .luna) -> some View {
        let w = IslandConst.expandedWidth, h = IslandConst.glance
        return ZStack(alignment: .topLeading) {
            IslandShape(width: w, height: h, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            SnapFillView(fill: fill, accent: accent(buddy), icon: { candidate in
                // The apps' own icons, running or not: the snapshot's windows
                // are made up. Flattened to 8-bit sRGB: an icon's own
                // representation takes the renderer to HDR, and the PNG
                // comes out washed out in an ordinary viewer.
                candidate.window.bundleId
                    .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                    .flatMap { sRGB(NSWorkspace.shared.icon(forFile: $0.path)) }
            })
            .frame(width: w - 2 * SnapIslandView.origin.x, height: h - IslandContentView.chrome)
            .offset(x: SnapIslandView.origin.x, y: SnapIslandView.origin.y)
            rail(h)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
    }

    /// Fill the rest after Xcode went to the left two thirds of a 14-inch
    /// MacBook Pro's 1512 × 944, with the windows given on the screen.
    private func fill(_ apps: [(String, String)], keyed: Bool = true) -> FillController {
        let usable = CGRect(x: 0, y: 38, width: 1512, height: 944)
        let controller = SnapController(mover: { _, t in .success(t) }, displays: { [usable] })
        let listed = apps.enumerated().map { i, app in
            CandidateWindow(pid: pid_t(100 + i), windowID: CGWindowID(1000 + i), bundleId: app.0, ownerName: app.1,
                            bounds: CGRect(x: 300 + i * 40, y: 200, width: 700, height: 500), layer: 0)
        }
        let fill = FillController(
            candidates: { listed },
            displays: { [usable] },
            rect: { frame, window, screen in controller.rect(for: frame, of: window, display: screen) },
            apply: { rect, window in controller.apply(rect: rect, to: window) },
            island: .init(open: {}, close: {}, takeKeys: { _, _ in 1 }, releaseKeys: { _ in }),
            footprint: { _ in })
        fill.offer(after: DraggedWindow(id: 1, frame: CGRect(x: 0, y: 38, width: 1008, height: 944), windowID: 1),
                   frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12), screen: 0, keyed: keyed)
        return fill
    }

    /// `image` drawn into a 48 × 48 sRGB bitmap.
    private func sRGB(_ image: NSImage) -> NSImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        let flat = NSImage(size: NSSize(width: 24, height: 24))
        flat.addRepresentation(rep)
        return flat
    }

    private let safari = ("com.apple.Safari", "Safari")
    private let terminal = ("com.apple.Terminal", "Terminal")
    private let notes = ("com.apple.Notes", "Notes")

    @Test func fillTwoChips() throws {
        try write(fillIsland(fill([safari, terminal])), "snap-fill-two")
    }

    @Test func fillFourChips() throws {
        try write(fillIsland(fill([safari, terminal, notes, safari])), "snap-fill-four")
    }

    /// After a shortcut or a drop: no digits, and the header names the click.
    @Test func fillClicked() throws {
        try write(fillIsland(fill([safari, terminal, notes], keyed: false)), "snap-fill-clicked")
    }

    /// The pointer on Terminal: its chip washes in the buddy's colour (the footprint shows the gap).
    @Test func fillHoveredChip() throws {
        let f = fill([safari, terminal, notes])
        f.hover(1, true)
        try write(fillIsland(f), "snap-fill-hovered")
        try write(fillIsland(f, buddy: .sprout), "snap-fill-hovered-sprout")
        try write(fillIsland(f, buddy: .ember), "snap-fill-hovered-ember")
    }

    // MARK: - The parked shelf

    /// The glance island with the parked shelf in it, as the panel draws it.
    private func parkedIsland(_ shelf: ParkedShelf) -> some View {
        let w = IslandConst.expandedWidth, h = IslandConst.glance
        return ZStack(alignment: .topLeading) {
            IslandShape(width: w, height: h, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            ParkedView(shelf: shelf, icon: { window in
                // As Fill's: the apps' own icons, flattened to 8-bit sRGB.
                window.bundleId
                    .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                    .flatMap { sRGB(NSWorkspace.shared.icon(forFile: $0.path)) }
            })
            .frame(width: w - 2 * SnapIslandView.origin.x, height: h - IslandContentView.chrome)
            .offset(x: SnapIslandView.origin.x, y: SnapIslandView.origin.y)
            rail(h)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
    }

    /// A shelf with `apps` parked, the first at 10:12 and each a few minutes on.
    private func shelf(_ apps: [(String, String)]) -> ParkedShelf {
        let bridge = ParkedShelfTests.Bridge()
        var times = (0..<apps.count).map { i in
            Calendar.current.date(bySettingHour: 10, minute: 12 + i * 7, second: 0, of: Date())!
        }
        let shelf = ParkedShelf(bridge: bridge, island: .init(close: {}, takeKeys: { _, _ in 1 }, releaseKeys: { _ in }),
                                now: { times.removeFirst() })
        for (i, app) in apps.enumerated() {
            let pid = pid_t(100 + i)
            let frame = CGRect(x: 100 + i * 40, y: 100, width: 800, height: 600)
            bridge.add(pid: pid, frame)
            bridge.apps[pid] = (app.0, app.1)
            shelf.park(DraggedWindow(id: Int(pid), frame: frame))
        }
        return shelf
    }

    private let xcode = ("com.apple.dt.Xcode", "Xcode")

    @Test func parkedOne() throws {
        try write(parkedIsland(shelf([safari])), "snap-parked-one")
    }

    @Test func parkedFour() throws {
        try write(parkedIsland(shelf([safari, notes, terminal, xcode])), "snap-parked-four")
    }
}
