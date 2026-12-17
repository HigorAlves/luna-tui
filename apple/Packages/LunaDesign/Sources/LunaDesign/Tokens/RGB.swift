import SwiftUI
import CoreGraphics

/// An opaque colour as three components, for mixing the way the study does.
public struct RGB: Equatable, Sendable {
    public var r: CGFloat, g: CGFloat, b: CGFloat

    public init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) { self.r = r; self.g = g; self.b = b }

    /// `#RRGGBB` or `RRGGBB`; anything else is mid grey.
    public init(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6, let packed = UInt32(digits, radix: 16) else { self.init(0.5, 0.5, 0.5); return }
        let byte = { (shift: UInt32) in CGFloat(packed >> shift & 0xFF) / 255 }
        self.init(byte(16), byte(8), byte(0))
    }

    public init(_ c: CGColor) {
        let k = c.components ?? [0.5, 0.5, 0.5]
        if k.count >= 3 { self.init(k[0], k[1], k[2]) } else { self.init(k[0], k[0], k[0]) }
    }

    public static let white = RGB(1, 1, 1)
    public static let black = RGB(0, 0, 0)

    public func mix(_ o: RGB, _ t: CGFloat) -> RGB { RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
    public func color(_ alpha: CGFloat = 1) -> Color { Color(.sRGB, red: r, green: g, blue: b, opacity: alpha) }
    public var luminance: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    public var hex: String { String(format: "#%02X%02X%02X", Int(r * 255 + 0.5), Int(g * 255 + 0.5), Int(b * 255 + 0.5)) }
}
