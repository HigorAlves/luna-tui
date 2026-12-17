import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// Each integration's own look in Settings: its logo from thesvg.org, black on
/// a light window and white on a dark one, its bare mark for a brand tile, and
/// its official colour. The island keeps colours of its own.
@MainActor
struct IntegrationBrandTests {

    /// `image` drawn as `appearance` would draw it, into a small RGBA bitmap.
    private func pixels(_ image: NSImage, _ appearance: NSAppearance.Name, side: Int = 48) -> [UInt8] {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32)!
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
        }
        return Array(UnsafeBufferPointer(start: rep.bitmapData, count: side * side * 4))
    }

    /// How much of the square is drawn, and how bright the drawn part is (0 black … 1 white).
    private func ink(_ image: NSImage, _ appearance: NSAppearance.Name) -> (coverage: Double, brightness: Double) {
        let p = pixels(image, appearance)
        var covered = 0, light = 0.0
        for i in stride(from: 0, to: p.count, by: 4) where p[i + 3] > 128 {
            covered += 1
            // Premultiplied, but these pixels are nearly opaque.
            light += (Double(p[i]) + Double(p[i + 1]) + Double(p[i + 2])) / (3 * Double(p[i + 3]))
        }
        return (Double(covered) / Double(p.count / 4), covered == 0 ? 0 : light / Double(covered))
    }

    @Test(arguments: Integration.allCases)
    func everyIntegrationHasALogoInBothAppearances(_ i: Integration) throws {
        let logo = try #require(NSImage(named: i.logoAsset), "\(i) logo")
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            #expect(ink(logo, look).coverage > 0.1, "\(i) draws something in \(look.rawValue)")
        }
    }

    /// The monochrome marks swap: black on a light window, white on a dark one.
    @Test(arguments: [Integration.github, .vercel])
    func monochromeLogosFollowTheAppearance(_ i: Integration) throws {
        let logo = try #require(NSImage(named: i.logoAsset))
        #expect(ink(logo, .aqua).brightness < 0.3, "\(i) is dark ink in light mode")
        #expect(ink(logo, .darkAqua).brightness > 0.7, "\(i) is light ink in dark mode")
    }

    @Test func claudeCodeHasItsLogo() throws {
        let logo = try #require(NSImage(named: IntegrationBrand.claudeCodeLogo))
        #expect(ink(logo, .darkAqua).coverage > 0.1)
    }

    @Test(arguments: Integration.allCases)
    func everyIntegrationHasABareMarkForItsTile(_ i: Integration) throws {
        let glyph = try #require(NSImage(named: i.glyphAsset), "\(i) glyph")
        #expect(glyph.isTemplate, "a template, so the tile tints it")
    }

    /// From thesvg.org's registry (/api/registry.json).
    @Test func theBrandColoursAreTheOfficialOnes() {
        let official: [Integration: String] = [
            .vercel: "#000000", .github: "#181717",
        ]
        for (i, hex) in official { #expect(i.brandColorHex == hex, "\(i)") }
    }

    /// Black and white marks would vanish on the black island, or all look alike.
    @Test func theIslandKeepsItsOwnPillColours() {
        let pills = Set(Integration.allCases.map(\.pillColorHex))
        #expect(pills.count == Integration.allCases.count, "every pill tells itself apart")
        #expect(!pills.contains("#000000") && !pills.contains("#181717"))
    }

    /// GitHub has no pane of its own: the machine's accounts are set up in Settings → Integrations → GitHub.
    @Test(arguments: Integration.allCases.filter { $0 != .github })
    func everyIntegrationOpensItsOwnPane(_ i: Integration) {
        #expect(SettingsPane(integration: i).integrationId == i.agentId)
    }
}

/// `integrations.vercel` off (Labs): Vercel leaves every list; GitHub always stays.
@MainActor
struct IntegrationFlagShownTests {
    @Test func vercelOffLeavesOnlyGitHub() {
        #expect(Integration.vercel.flag == .integrationsVercel && Integration.github.flag == nil)
        #expect(Integration.shown { _ in false } == [.github])
        #expect(Integration.shown { _ in true } == [.vercel, .github])
    }
}
