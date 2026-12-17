import SwiftUI

/// The island's motion, named once.
///
/// Some sixty animation sites had grown thirty-four curve and duration pairs
/// between them — eleven springs, five ease-in-out lengths, three curves for
/// going into a session and back — so one gesture moved differently depending
/// on which file drew it. A site now says what it is doing and the value
/// lives here.
///
/// Springs wherever something can be reversed half-way: a spring retargets
/// with the velocity it has, where a timed curve starts over from rest.
///
/// Every token is a function of Reduce Motion. With it on each is the same
/// short ease, with no bounce, and `scale` takes the size change out of a
/// gesture so it only fades. Views read
/// `@Environment(\.accessibilityReduceMotion)` and pass it in; the loops the
/// study stops (docs/design/island/island-redesign.html, `prefers-reduced-motion`)
/// hold still in `LoopLayer` and the ticker.
public enum Motion {

    /// What every token is with Reduce Motion on.
    public static let reduced = Animation.easeInOut(duration: 0.2)

    // MARK: - The shell

    /// The shell growing, by mode or by view.
    public static func open(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .spring(duration: 0.5, bounce: 0.28)
    }

    /// The shell shrinking, by mode or by view. No bounce: a shape that closes
    /// past its size and comes back reads as a glitch, where one that opens
    /// past it reads as weight.
    public static func close(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .spring(duration: 0.35, bounce: 0)
    }

    /// Whether going from one size to another is a shrink: nothing grows and
    /// something gets smaller. A change of view between two heights is one
    /// exactly as a change of mode is.
    public static func shrinks(from old: CGSize, to new: CGSize) -> Bool {
        new.width <= old.width && new.height <= old.height && new != old
    }

    /// The one curve the shell, the buddy and the content move on between two
    /// sizes.
    public static func morph(from old: CGSize, to new: CGSize, _ reduceMotion: Bool) -> Animation {
        shrinks(from: old, to: new) ? close(reduceMotion) : open(reduceMotion)
    }

    // MARK: - Content

    /// How long a view takes to leave. The next one waits this long to
    /// arrive, so the two never show at once — except under Reduce Motion,
    /// where they cross-fade.
    public static func contentLeave(_ reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0.2 : 0.16
    }

    /// A view leaving on a tab change.
    public static func contentOut(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .easeIn(duration: contentLeave(false))
    }

    /// A view arriving on a tab change. `waits` is false for one that never
    /// left the tree — the user went back to it mid-fade — which comes
    /// straight back from where it is instead of waiting out a leave that is
    /// its own.
    public static func contentIn(_ reduceMotion: Bool, waits: Bool = true) -> Animation {
        if reduceMotion { return reduced }
        let arrive = Animation.spring(duration: 0.4, bounce: 0.2)
        return waits ? arrive.delay(contentLeave(false)) : arrive
    }

    // MARK: - Small gestures

    /// The header pill moving to another tab; going into a session and back.
    public static func select(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .spring(duration: 0.3, bounce: 0.2)
    }

    /// Something small arriving with a bounce: a chip, a pip, a snap zone
    /// under the pointer, the drag ghost, a toast.
    public static func pop(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .spring(duration: 0.25, bounce: 0.4)
    }

    /// One thing giving way to another in place: the closed island's slot,
    /// the buddy hiding behind a canvas, a glow changing colour, a command
    /// unfolding.
    public static func fade(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .easeInOut(duration: 0.25)
    }

    /// Feedback under the pointer: a button's hover fill and its press, a
    /// label following the zone hovered.
    public static func press(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .snappy(duration: 0.15)
    }

    /// Digits rolling over.
    public static func tick(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .snappy(duration: 0.28)
    }

    /// A transcript following its newest message.
    public static func follow(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .easeOut(duration: 0.2)
    }

    /// The snapping footprint on the screen fading in and out, and gliding
    /// from one zone's rect to the next. Core Animation runs it, so it is a
    /// length, not a SwiftUI curve; Reduce Motion shows it and moves it at once.
    public static func footprint(_ reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : 0.14
    }

    /// A gesture's change of size, which Reduce Motion takes out: the view
    /// stays as large as it is and only fades.
    public static func scale(_ scale: CGFloat, _ reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 1 : scale
    }

    // MARK: - Loops

    /// The loops Core Animation runs (`LoopLayer`) and the ticker's shimmer,
    /// at the study's values. Reduce Motion stops them: they hold still.
    public enum Loop {
        /// The spinner's turn, linear.
        public static let spin: TimeInterval = 0.9
        /// The pulse's ring growing as it fades, easing out.
        public static let pulse: TimeInterval = 1.6
        /// The shimmer's sweep across the ticker's current step, linear.
        public static let shimmer: TimeInterval = 2.4
        /// One swell of a typing dot; it swells and settles in turn.
        public static let dot: TimeInterval = 0.45
        /// How far behind the dot before it each typing dot runs.
        public static let dotStagger: TimeInterval = 0.14
        /// A board card's border band: one lap while its agent works, linear.
        public static let orbit: TimeInterval = 3
    }
}
