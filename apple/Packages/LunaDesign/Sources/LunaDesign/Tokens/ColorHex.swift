import SwiftUI

extension Color {
    /// This colour with `amount` (0…1) added to each sRGB channel, capped at
    /// white: how the island lifts a fill under the pointer.
    public func lighter(by amount: Double) -> Color {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return self }
        let lift = { (channel: CGFloat) in Swift.min(1, Double(channel) + amount) }
        return Color(red: lift(rgb.redComponent), green: lift(rgb.greenComponent), blue: lift(rgb.blueComponent))
    }

    /// An sRGB colour from `#RRGGBB` (the # optional); black when it cannot be read.
    public init(hex: String) {
        let packed = UInt64(hex.trimmingPrefix("#"), radix: 16) ?? 0
        let channel = { (shift: UInt64) in Double(packed >> shift & 0xFF) / 255 }
        self.init(.sRGB, red: channel(16), green: channel(8), blue: channel(0))
    }
}
