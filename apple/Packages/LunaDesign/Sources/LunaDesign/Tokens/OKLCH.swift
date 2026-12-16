import Foundation

/// OKLCH, the perceptual colour space the buddy themes are derived in, and
/// WCAG contrast. Hues and lightness hold their meaning across buddies here,
/// which they do not in HSB. Constants are Björn Ottosson's.
public enum OKLCH {
    public struct LCh: Equatable, Sendable { public var L: Double, C: Double, h: Double }

    public static func rgb(hex: String) -> RGB { RGB(hex: hex) }

    public static func oklch(hex: String) -> LCh {
        let c = RGB(hex: hex)
        let (r, g, b) = (lin(Double(c.r)), lin(Double(c.g)), lin(Double(c.b)))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let h = atan2(B, A) * 180 / .pi
        return LCh(L: L, C: hypot(A, B), h: (h + 360).truncatingRemainder(dividingBy: 360))
    }

    /// Into sRGB by giving up chroma, never hue or lightness.
    public static func hex(L: Double, C: Double, h: Double) -> String {
        var c = C
        for _ in 0..<40 {
            let v = linear(L: L, C: c, h: h)
            if v.allSatisfy({ $0 >= -0.0005 && $0 <= 1.0005 }) { return encode(v) }
            c *= 0.94
        }
        return encode(linear(L: L, C: 0, h: h))
    }

    /// WCAG 2 contrast ratio, 1…21.
    public static func contrast(_ a: String, _ b: String) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    public static func luminance(_ hex: String) -> Double {
        let c = RGB(hex: hex)
        return 0.2126 * lin(Double(c.r)) + 0.7152 * lin(Double(c.g)) + 0.0722 * lin(Double(c.b))
    }

    // MARK: - Private

    private static func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func gam(_ c: Double) -> Double { c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055 }

    private static func linear(L: Double, C: Double, h: Double) -> [Double] {
        let A = C * cos(h * .pi / 180), B = C * sin(h * .pi / 180)
        let l = pow(L + 0.3963377774 * A + 0.2158037573 * B, 3)
        let m = pow(L - 0.1055613458 * A - 0.0638541728 * B, 3)
        let s = pow(L - 0.0894841775 * A - 1.2914855480 * B, 3)
        return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s]
    }

    private static func encode(_ v: [Double]) -> String {
        let c = v.map { CGFloat(min(1, max(0, gam($0)))) }
        return RGB(c[0], c[1], c[2]).hex
    }
}
