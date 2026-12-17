import SwiftUI
import LunaDesign

// The window's composer selectors on the island's black
// (docs/design/island/island-redesign.html, "Components" · ComposerChip,
// PopoverList, dark): the same `ComposerChip` and `PopoverList`
// (`Views/Agents/ComposerSelectors.swift`), not a fork. The island follows
// no appearance of its own, so these are told they sit on black.

extension View {
    /// Draws the window's components as they read on the island's black,
    /// whatever the Mac's appearance: the dark scheme (their `.primary`, the
    /// theme's dark accent and the dark tile), and a chip at rest on a faint
    /// tile, as the notch draws it.
    public func onNotchBlack() -> some View {
        environment(\.colorScheme, .dark)
            .environment(\.composerChipRestsOnTile, true)
    }
}

/// The surface a `PopoverList` opens on in the notch: near-black, a hairline
/// edge, a 12-point radius.
public struct NotchPopoverSurface<Content: View>: View {
    @ViewBuilder public let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public static var fill: Color { Color(hex: "#1C1B22") }

    public var body: some View {
        content()
            .padding(.vertical, 2)
            .background(Self.fill, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            .onNotchBlack()
    }
}
