import AppKit

/// Compares images the way the icon tests need: AppKit hands back its own copy
/// of an app icon, not the image it was given, so identity tells nothing; a
/// small thumbnail does.
@MainActor
enum ImageCompare {
    /// How many pixels wide `image` is drawn at `scale` — the asset catalog picks the 1×, 2× or 3× file.
    static func pixelWidth(_ image: NSImage, at scale: CGFloat) -> Int? {
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil,
                             hints: [.ctm: AffineTransform(scale: scale)])?.width
    }

    /// `image` drawn into a small RGBA bitmap.
    static func thumb(_ image: NSImage?, side: Int = 24) -> [UInt8]? {
        guard let image, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return Array(UnsafeBufferPointer(start: rep.bitmapData, count: side * side * 4))
    }

    /// The two look the same, within a few levels per channel on average.
    static func same(_ a: NSImage?, _ b: NSImage?, tolerance: Double = 3) -> Bool {
        guard let a = thumb(a), let b = thumb(b) else { return false }
        let diff = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(diff) / Double(a.count) < tolerance
    }
}
