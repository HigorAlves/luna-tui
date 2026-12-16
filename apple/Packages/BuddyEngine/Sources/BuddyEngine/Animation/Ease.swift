import CoreGraphics

/// The curves every animation in the app is eased by, and the arithmetic
/// around them: `t` runs 0 → 1 and so does the result, past 1 for `back`.
public enum Ease: Sendable {
    /// Fast, then settling: a cubic out.
    public static func out(_ t: CGFloat) -> CGFloat { 1 - pow(1 - t, 3) }
    /// Slow, then fast: a cubic in.
    static func easeIn(_ t: CGFloat) -> CGFloat { pow(t, 3) }
    /// Slow at both ends: a cubic in for the first half, out for the second.
    public static func inOut(_ t: CGFloat) -> CGFloat { t < 0.5 ? 4 * pow(t, 3) : 1 - pow(2 - 2 * t, 3) / 2 }
    /// No easing at all.
    public static func lin(_ t: CGFloat) -> CGFloat { t }

    /// Overshoot constants. The body's springs overshoot gently; the greeting
    /// and the upload keep the classic back curve.
    enum Overshoot {
        /// The body's emotes and morphs.
        static let body: CGFloat = 1.3
        /// The greeting (`GreetMoments`).
        static let greeting: CGFloat = 1.70158
    }

    /// Passed around as a function value (`ease: Ease.back`), so it takes one
    /// argument; the overshoot variant is named separately.
    public static func back(_ t: CGFloat) -> CGFloat { backOvershoot(t, Overshoot.body) }

    /// Past the end and back: how far past is `c1`.
    static func backOvershoot(_ t: CGFloat, _ c1: CGFloat) -> CGFloat {
        let late = t - 1
        return 1 + (c1 + 1) * pow(late, 3) + c1 * pow(late, 2)
    }

    // MARK: - Shared scalar helpers
    //
    // These lived three times over: in the engine, in the file drop and in the
    // greeting. The arithmetic now exists once.

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    public static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(hi, max(lo, v)) }
    /// Normalises `t` into 0...1 across the segment `a...b`.
    static func seg(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { clamp((t - a) / (b - a), 0, 1) }
}
