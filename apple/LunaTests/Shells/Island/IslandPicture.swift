import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// A view drawn as the open island draws it — on the island's black, at one
/// pixel a point — and read back in sRGB, y-down from the top-left like the
/// island's own coordinates. What the pixel tests of the snapping views read.
@MainActor
struct IslandPicture {
    let width: Int
    let height: Int
    /// RGBA, 8 bits a channel, opaque.
    private let bytes: [UInt8]

    init(_ view: some View, height islandHeight: CGFloat) throws {
        let renderer = ImageRenderer(content: view
            .frame(width: IslandConst.expandedWidth, height: islandHeight, alignment: .topLeading)
            .background(Color.black)
            .environment(\.colorScheme, .dark).lunaEnvironment())
        renderer.scale = 1
        guard let image = renderer.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Unreadable() }
        let (w, h) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw Unreadable() }
        self.width = w
        self.height = h
        self.bytes = bytes
    }

    private struct Unreadable: Error {}

    func rgb(_ p: CGPoint) -> (r: Int, g: Int, b: Int) {
        let x = min(max(Int(p.x), 0), width - 1), y = min(max(Int(p.y), 0), height - 1)
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    func white(_ p: CGPoint) -> Int { rgb(p).g }

    /// How many pixels in `rect` (the whole picture by default) are `matching`.
    func count(in rect: CGRect? = nil, _ matching: ((r: Int, g: Int, b: Int)) -> Bool) -> Int {
        let r = (rect ?? CGRect(x: 0, y: 0, width: width, height: height))
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull else { return 0 }
        var n = 0
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) where matching(rgb(CGPoint(x: x, y: y))) { n += 1 }
        }
        return n
    }
}
