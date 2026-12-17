import Foundation
import CoreGraphics

/// Two windows that share an edge, and how one follows when the other's edge
/// is dragged. Pure: `LinkedEdgesController` watches the windows and moves the
/// partner with what this returns.
enum LinkedEdges {

    struct Link: Equatable, Sendable {
        enum Edge: Equatable, Sendable {
            /// Side by side: the left window's right edge is the right one's left.
            case vertical
            /// Stacked: the top window's bottom edge is the bottom one's top.
            case horizontal
        }
        var edge: Edge
        /// Whether the first window given is the left (or top) one.
        var aFirst: Bool
    }

    enum Follow: Equatable, Sendable {
        /// Move the partner here.
        case move(CGRect)
        /// The windows no longer share an edge on purpose: forget the link.
        case unlink
        /// Nothing the partner needs to answer.
        case none
    }

    /// Apps round frames; two points either way is the same edge.
    static let tolerance: CGFloat = 2
    /// The smallest share of the pair a follow leaves either window.
    static let floor: CGFloat = 0.25

    /// The edge `a` and `b` share: `gap` apart — snapping's padding, which
    /// leaves that much between two tiles — within `tolerance`, and
    /// overlapping along it by at least half the shorter window, so two
    /// windows meeting at a corner are not a pair.
    static func link(_ a: CGRect, _ b: CGRect, gap: CGFloat = 0) -> Link? {
        func overlaps(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> Bool {
            min(a1, b1) - max(a0, b0) >= min(a1 - a0, b1 - b0) / 2
        }
        func apart(_ near: CGFloat, _ far: CGFloat) -> Bool { abs(far - near - gap) <= tolerance }
        if overlaps(a.minY, a.maxY, b.minY, b.maxY) {
            if apart(a.maxX, b.minX) { return Link(edge: .vertical, aFirst: true) }
            if apart(b.maxX, a.minX) { return Link(edge: .vertical, aFirst: false) }
        }
        if overlaps(a.minX, a.maxX, b.minX, b.maxX) {
            if apart(a.maxY, b.minY) { return Link(edge: .horizontal, aFirst: true) }
            if apart(b.maxY, a.minY) { return Link(edge: .horizontal, aFirst: false) }
        }
        return nil
    }

    /// What the partner does when `moved` went from `old` to `new`, the two
    /// `gap` apart.
    ///
    /// Only a resize from the shared edge carries the partner along, one gap
    /// from it. A drag (the origin moved, the size did not) or a resize from
    /// the far edge says the user is placing the window somewhere else, so
    /// the link goes.
    static func follow(moved old: CGRect, to new: CGRect, partner: CGRect, gap: CGFloat = 0) -> Follow {
        guard let link = link(old, partner, gap: gap) else { return .unlink }
        let resized = !near(old.width, new.width) || !near(old.height, new.height)
        let shifted = !near(old.minX, new.minX) || !near(old.minY, new.minY)
        if shifted && !resized { return .unlink }

        // Along the link's axis: the moved window's shared edge and far edge,
        // before and after, and whether it is the first (left or top) one.
        let vertical = link.edge == .vertical
        let lo = { (r: CGRect) in vertical ? r.minX : r.minY }
        let hi = { (r: CGRect) in vertical ? r.maxX : r.maxY }
        let first = link.aFirst
        let sharedMoved = first ? !near(hi(old), hi(new)) : !near(lo(old), lo(new))
        let farMoved = first ? !near(lo(old), lo(new)) : !near(hi(old), hi(new))
        if farMoved { return .unlink }
        guard sharedMoved else { return .none }

        // The pair spans from the moved window's far edge to the partner's;
        // the shared edge stays a quarter of that from either end.
        let start = first ? lo(new) : lo(partner)
        let end = first ? hi(partner) : hi(new)
        let span = end - start
        let wanted = first ? hi(new) : lo(new)
        let edge = min(max(wanted, start + span * floor), end - span * floor).rounded()
        // The partner's own edge, the gap beyond the moved one's.
        let near = first ? edge + gap : edge - gap

        var p = partner
        switch (vertical, first) {
        case (true, true):   p = CGRect(x: near, y: p.minY, width: p.maxX - near, height: p.height)
        case (true, false):  p = CGRect(x: p.minX, y: p.minY, width: near - p.minX, height: p.height)
        case (false, true):  p = CGRect(x: p.minX, y: near, width: p.width, height: p.maxY - near)
        case (false, false): p = CGRect(x: p.minX, y: p.minY, width: p.width, height: near - p.minY)
        }
        return .move(p)
    }

    private static func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= tolerance }
}
