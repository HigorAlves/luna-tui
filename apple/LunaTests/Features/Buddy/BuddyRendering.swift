import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Renders a buddy through the real engine into pixels, for tests that
/// check what is drawn rather than how.
@MainActor
enum BuddyRendering {

    /// One frame of `engine`, drawn the way `BotCanvasView` draws it — now,
    /// or at `time` on the engine's clock.
    static func image(of engine: BotEngine, size: CGFloat = 120, scale: CGFloat = 2, at time: Double? = nil) -> CGImage? {
        let t = time ?? CACurrentMediaTime()
        let view = Canvas { ctx, sz in engine.drawAll(context: ctx, size: sz, at: t) }
            .frame(width: size, height: size)
        let r = ImageRenderer(content: view.lunaEnvironment())
        r.scale = scale
        return r.cgImage
    }

    /// A fresh engine showing `id`, advanced one frame.
    static func engine(_ id: BuddyID, state: BotState = .idle, cue: StateCue = .none,
                       setup: (BotEngine) -> Void = { _ in }) -> BotEngine {
        let e = BotEngine()
        e.buddy = id
        e.cue = cue
        setup(e)
        e.setState(state, force: true)
        for _ in 0..<3 { e.update(dt: 1.0 / 60) }
        return e
    }

    static func image(_ id: BuddyID, state: BotState = .idle, cue: StateCue = .none, size: CGFloat = 120,
                      setup: (BotEngine) -> Void = { _ in }) -> CGImage? {
        image(of: engine(id, state: state, cue: cue, setup: setup), size: size)
    }

    /// RGBA bytes, premultiplied, row by row.
    static func pixels(_ img: CGImage) -> (bytes: [UInt8], width: Int, height: Int) {
        let w = img.width, h = img.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (bytes, w, h)
    }

    /// The share of pixels at least `alpha` opaque.
    static func coverage(_ img: CGImage, alpha: UInt8 = 128) -> Double {
        let (b, w, h) = pixels(img)
        var n = 0
        for i in stride(from: 3, to: b.count, by: 4) where b[i] >= alpha { n += 1 }
        return Double(n) / Double(w * h)
    }

    /// The un-premultiplied colour at the image's centre.
    static func centre(_ img: CGImage) -> (r: Double, g: Double, b: Double, a: Double) {
        let (b, w, h) = pixels(img)
        let i = ((h / 2) * w + w / 2) * 4
        let a = Double(b[i + 3]) / 255
        guard a > 0 else { return (0, 0, 0, 0) }
        return (Double(b[i]) / 255 / a, Double(b[i + 1]) / 255 / a, Double(b[i + 2]) / 255 / a, a)
    }
}
