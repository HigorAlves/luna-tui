import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders every buddy — states, cues, emotes, the mailbox — into one PNG
/// sheet for a person to compare with docs/design/animations/buddy-roster.html.
/// Opt-in: `LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/BuddySnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct BuddySnapshot {

    /// One cell: a label, and how to set the engine up.
    private struct Cell { let label: String; let state: BotState; let cue: StateCue; let setup: (BotEngine) -> Void }

    private var cells: [Cell] {
        var c: [Cell] = [
            Cell(label: "idle", state: .idle, cue: .none) { _ in },
            Cell(label: "working · ring+pip", state: .working, cue: .ringPip) { _ in },
            Cell(label: "approval · ring+pip", state: .approval, cue: .ringPip) { _ in },
            Cell(label: "error · glow", state: .error, cue: .glow) { _ in },
            Cell(label: "sleeping", state: .sleeping, cue: .ringPip) { _ in },
            Cell(label: "tinted", state: .working, cue: .none) { $0.tintBody = true },
            Cell(label: "mailbox", state: .idle, cue: .none) { $0.morph = 1 },
        ]
        for e: BotEmote in [.love, .surprised, .laugh, .sad, .annoyed, .confused] {
            c.append(Cell(label: e.rawValue, state: .idle, cue: .none) { $0.triggerEmote(e, duration: 2, silent: true) })
        }
        return c
    }

    @Test func renderEveryBuddy() throws {
        try render(BuddyID.allCases, to: "buddies.png")
        for id in BuddyID.allCases { try render([id], to: "buddy-\(id.rawValue).png") }
    }

    /// Each buddy's greeting and file drop at their beats, one row per buddy, as the app draws them.
    @Test func renderTheMoments() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let greet: [CGFloat] = [0.81, 1.44, 1.98, 2.52, 3.51], drop: [CGFloat] = [2.365, 2.75, 3.135, 3.96, 5.06, 5.83]
        let T = DropTimes(upload: 2.0)
        var rows: [[CGImage]] = []
        for id in BuddyID.allCases {
            var row: [CGImage] = []
            let g = MomentPlayer(buddy: id, moment: GreetMoments.moment(id), settings: BuddySettings())
            for t in greet { row.append(try frame(640, 150) { ctx in drawGreeting(ctx, player: g, t: t, tc: .infinity) }) }
            let d = MomentPlayer(buddy: id, moment: DropMoments.moment(id, T), settings: BuddySettings())
            d.start(at: T.drop)
            for t in drop {
                row.append(try frame(640, 176) { ctx in
                    d.advance(to: t)
                    let m = d.moment, p = DropMoments.pose(m, t: t, T)
                    ctx.fill(BuddyKit.roundedRect(10, 42, 620, 124, 20), with: .color(Color(red: 0.05, green: 0.055, blue: 0.063)))
                    m.back?(ctx, t); d.draw(ctx, p); m.front?(ctx, t, p)
                })
            }
            rows.append(row)
        }
        try writeSheet(rows, to: dir.appendingPathComponent("moments.png"))
    }

    private func frame(_ w: CGFloat, _ h: CGFloat, _ draw: @escaping (GraphicsContext) -> Void) throws -> CGImage {
        let r = ImageRenderer(content: Canvas { ctx, _ in draw(ctx) }.frame(width: w, height: h).background(Color.black))
        r.scale = 1
        return try #require(r.cgImage)
    }

    private func writeSheet(_ rows: [[CGImage]], to url: URL) throws {
        let W = rows.map { $0.reduce(0) { $0 + $1.width + 4 } }.max() ?? 1, H = rows.reduce(0) { $0 + ($1.map(\.height).max() ?? 0) + 4 }
        let ctx = try #require(CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 0.15, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        var y = H
        for row in rows {
            let h = row.map(\.height).max() ?? 0
            y -= h + 4
            var x = 0
            for img in row { ctx.draw(img, in: CGRect(x: x, y: y + h - img.height, width: img.width, height: img.height)); x += img.width + 4 }
        }
        let image = try #require(ctx.makeImage())
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: url)
    }

    /// Settings → Buddy, light and dark.
    @Test func renderTheSettingsPane() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSAppearance.current = NSAppearance(named: appearance)
            let view = BuddySettingsPane(state: IslandState.shared, flash: { _ in })
                .padding(28).frame(width: 600).background(SettingsTheme.page)
                .environment(\.colorScheme, name == "dark" ? .dark : .light)
            let r = ImageRenderer(content: view.lunaEnvironment())
            r.scale = 2
            let image = try #require(r.nsImage)
            let tiff = try #require(image.tiffRepresentation)
            let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("settings-buddy-\(name).png"))
        }
    }

    private func render(_ ids: [BuddyID], to name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let cell: CGFloat = 120, cells = self.cells
        let sheet = VStack(alignment: .leading, spacing: 4) {
            ForEach(ids, id: \.self) { id in
                HStack(spacing: 4) {
                    Text(id.displayName).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).frame(width: 60, alignment: .leading)
                    ForEach(cells.indices, id: \.self) { i in
                        let c = cells[i]
                        let engine = BuddyRendering.engine(id, state: c.state, cue: c.cue) { e in
                            c.setup(e)
                            for _ in 0..<20 { e.update(dt: 1.0 / 60) }
                        }
                        let t = CACurrentMediaTime()
                        VStack(spacing: 0) {
                            Canvas { ctx, sz in engine.drawAll(context: ctx, size: sz, at: t) }.frame(width: cell, height: cell)
                            Text(c.label).font(.system(size: 8)).foregroundStyle(.gray)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
        let r = ImageRenderer(content: sheet.lunaEnvironment())
        r.scale = 2
        let image = try #require(r.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent(name))
    }
}
