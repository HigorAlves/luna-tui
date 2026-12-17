import Foundation
import CoreGraphics

/// Buddy body geometry — the one implementation of it.
///
/// Holds both silhouettes: the superellipse disc (Luna, and the mailbox it
/// morphs into) and the rounded star (Starfy).
///
/// The disc is a superellipse: `|x/hw|^n + |y/hh|^n = 1`, sampled as a closed
/// polygon. A higher degree is boxier; degree 2 is exactly an ellipse. The
/// degree and half-extents belong to the buddy, so they live on
/// `BuddySkin`, not here — changing them changes how Luna looks and must
/// be checked against `docs/design/animations/buddy-roster.html`.
public enum BuddyShape: Sendable {

    /// Samples the superellipse as a closed polygon. The last point repeats the
    /// first, so callers can `move` to `[0]` and `line` to the rest.
    public static func superellipse(halfWidth hw: CGFloat, halfHeight hh: CGFloat,
                             degree n: CGFloat, segments: Int) -> [CGPoint] {
        let exponent = 2 / n
        return (0...segments).map { i in
            let a = CGFloat(i) / CGFloat(segments) * .pi * 2
            let ca = cos(a), sa = sin(a)
            return CGPoint(
                x: hw * (ca >= 0 ? pow(ca, exponent) : -pow(-ca, exponent)),
                y: hh * (sa >= 0 ? pow(sa, exponent) : -pow(-sa, exponent))
            )
        }
    }

    /// A rounded star, sampled as a closed polygon.
    ///
    /// The radius is a smooth function of angle rather than sharp corners
    /// joined by fillets:
    ///
    ///     r(t) = ri + (ro - ri) * ((1 + cos(points * t)) / 2) ^ pointiness
    ///
    /// which gives rounded points for free and, with a high `innerRadius`,
    /// keeps a round core the face can sit on. A classic sharp star has
    /// nowhere to put eyes at pill size.
    ///
    /// `t` is measured from straight up, so a point — not a valley — sits at
    /// the top whatever `points` is.
    static func roundStar(outerRadius ro: CGFloat, innerRadius ri: CGFloat,
                          points: Int, pointiness: CGFloat,
                          segments: Int) -> [CGPoint] {
        (0...segments).map { i in
            let t = CGFloat(i) / CGFloat(segments) * .pi * 2
            let lobe = pow((1 + cos(CGFloat(points) * t)) / 2, pointiness)
            let r = ri + (ro - ri) * lobe
            // Rotate so t = 0 points up rather than right.
            let a = t - .pi / 2
            return CGPoint(x: cos(a) * r, y: sin(a) * r)
        }
    }

    /// The body mid-morph between the superellipse blob and the mailbox rounded
    /// rect. Every vertex is lerped independently, which is what keeps the
    /// transition continuous instead of swapping one shape for another.
    static func body(halfWidth hw: CGFloat, halfHeight hh: CGFloat,
                     degree n: CGFloat, segments: Int,
                     morph: CGFloat,
                     mailboxHalfWidth mw: CGFloat, mailboxHalfHeight mh: CGFloat,
                     mailboxCornerRadius mr: CGFloat) -> [CGPoint] {
        let blob = superellipse(halfWidth: hw, halfHeight: hh, degree: n, segments: segments)
        guard morph >= 0.005 else { return blob }

        return blob.enumerated().map { i, p in
            let a = CGFloat(i) / CGFloat(segments) * .pi * 2
            let target = rayRoundedRect(ca: cos(a), sa: sin(a),
                                        halfWidth: mw, halfHeight: mh, cornerRadius: mr)
            return CGPoint(x: p.x + (target.x - p.x) * morph,
                           y: p.y + (target.y - p.y) * morph)
        }
    }

    /// Where the ray in direction `(ca, sa)` leaves a rounded rect of the given
    /// half-extents: through a straight side when it reaches the bounding box
    /// within that side's straight stretch, otherwise through the corner's
    /// arc, where it crosses it on the way out.
    static func rayRoundedRect(ca: CGFloat, sa: CGFloat,
                               halfWidth W: CGFloat, halfHeight H: CGFloat,
                               cornerRadius cr: CGFloat) -> CGPoint {
        let eps: CGFloat = 1e-6
        let toSide = abs(ca) > eps ? W / abs(ca) : .infinity, toTop = abs(sa) > eps ? H / abs(sa) : .infinity
        let reach = min(toSide, toTop)
        let onBox = CGPoint(x: ca * reach, y: sa * reach)
        if abs(onBox.x) <= W - cr + eps || abs(onBox.y) <= H - cr + eps { return onBox }
        let centre = CGPoint(x: (ca >= 0 ? 1 : -1) * (W - cr), y: (sa >= 0 ? 1 : -1) * (H - cr))
        let along = ca * centre.x + sa * centre.y
        let t = along + sqrt(max(0, along * along - (centre.x * centre.x + centre.y * centre.y - cr * cr)))
        return CGPoint(x: ca * t, y: sa * t)
    }
}
