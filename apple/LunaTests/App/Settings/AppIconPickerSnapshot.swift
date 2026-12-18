import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore

/// Renders Settings → General's app icon picker to PNGs for a person to look
/// at, each choice selected, light and dark. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct AppIconPickerSnapshot {
    @Test func renderEveryChoiceLightAndDark() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for choice in AppIconChoice.allCases {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSAppearance.current = NSAppearance(named: appearance)
                let view = AppIconPicker(selection: .constant(choice))
                    .padding(28)
                    .frame(width: 556)
                    .background(SettingsTheme.page)
                    .environment(\.colorScheme, name == "dark" ? .dark : .light)
                let renderer = ImageRenderer(content: view.lunaEnvironment())
                renderer.scale = 2
                let image = try #require(renderer.nsImage)
                let tiff = try #require(image.tiffRepresentation)
                let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("app-icon-picker-\(choice.rawValue)-\(name).png"))
            }
        }
    }
}
