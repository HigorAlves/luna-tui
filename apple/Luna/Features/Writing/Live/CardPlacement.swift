import CoreGraphics

/// Where the polish card opens, in AppKit's y-up space: under the selection
/// when the app can say where it is, else under the pointer; flipped near an
/// edge, and always inside the visible frame of the screen it opened on.
enum CardPlacement {
    enum Anchor: Equatable, Sendable {
        /// The selection's rect, y-up.
        case selection(CGRect)
        case pointer(CGPoint)
    }

    static let gap: CGFloat = 8
    static let margin: CGFloat = 8
    static let pointerOffset = CGSize(width: 12, height: 16)

    static func origin(for size: CGSize, anchor: Anchor, screens: [DesktopSpace.Screen]) -> CGPoint {
        let point: CGPoint = switch anchor {
        case .selection(let rect): CGPoint(x: rect.minX, y: rect.midY)
        case .pointer(let point): point
        }
        let area = (screens.first { $0.frame.contains(point) } ?? screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 10_000, height: 10_000)

        var origin: CGPoint
        switch anchor {
        case .selection(let rect):
            origin = CGPoint(x: rect.minX, y: rect.minY - gap - size.height)
            if origin.y < area.minY + margin { origin.y = rect.maxY + gap }
        case .pointer(let p):
            origin = CGPoint(x: p.x + pointerOffset.width, y: p.y - pointerOffset.height - size.height)
            if origin.x + size.width > area.maxX - margin { origin.x = p.x - pointerOffset.width - size.width }
            if origin.y < area.minY + margin { origin.y = p.y + pointerOffset.height }
        }
        origin.x = min(max(origin.x, area.minX + margin), area.maxX - margin - size.width)
        origin.y = min(max(origin.y, area.minY + margin), area.maxY - margin - size.height)
        return origin
    }
}
