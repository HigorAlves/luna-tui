import SwiftUI
import LunaDesign
import BuddyEngine

/// The whole of the island's panel, 720 × 344: the island hanging from its
/// top centre and, around it, nothing — clear, and let through to the apps
/// below. Files dropped on it are AppKit's (`FileDropNSView`), so SwiftUI's
/// hit-testing is left alone.
struct IslandRootView: View {
    /// The same singleton every other view holds directly; it was injected
    /// through the environment only because @EnvironmentObject required it.
    private var state: IslandState { .shared }
    /// The island's state machine, which knows when an open island is due to
    /// close: the countdown bar follows it. Nil shows no bar.
    var fsm: IslandStateMachine? = nil

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            IslandContainer(state: state, fsm: fsm).frame(maxWidth: .infinity)
        }
        .ignoresSafeArea()
        // The hosting view's type stays `NSHostingView<IslandRootView>`, so the root applies the
        // environment itself (`LunaEnvironmentTests` knows it).
        .lunaEnvironment()
    }
}

// MARK: - Island shell

/// What the island is drawn as: a mode and a view, cut to a notch.
///
/// `IslandState` says what the island should be; `IslandContainer` keeps one of
/// these for what it is drawing and moves it to the other inside a single
/// animated transaction. Everything that moves in the morph — the black shape,
/// the buddy, which content is mounted — reads this, never `IslandState`, so
/// they cannot move on different curves.
struct IslandShell: Equatable {
    var mode: IslandMode
    var view: IslandView
    var notch: CGSize

    @MainActor init(_ state: IslandState) {
        mode = state.mode
        view = state.view
        notch = CGSize(width: state.notchWidth, height: state.notchHeight)
    }

    init(mode: IslandMode, view: IslandView,
         notch: CGSize = CGSize(width: IslandConst.notchWidth, height: IslandConst.notchHeight)) {
        self.mode = mode
        self.view = view
        self.notch = notch
    }

    var size: CGSize {
        let (w, h) = islandSize(mode: mode, view: view, nw: notch.width, nh: notch.height)
        return CGSize(width: w, height: h)
    }

    var cornerRadius: CGFloat {
        mode == .expanded ? IslandConst.expandedCorner : IslandConst.roundedCorner
    }

    /// The views the upload canvas plays through, from the drag to the choice.
    static let uploadFlow: Set<IslandView> = [.upload, .uploading, .choose]

    /// How the island gets from this to `next`, or nil to follow at once.
    ///
    /// Growing opens and shrinking closes, whether the mode changed or only
    /// the view: a session (320) going back to Home (160) used to bounce,
    /// because every change of view took the open spring. A notch of another
    /// size alone is another screen, which the closed island is cut to
    /// without ceremony.
    func animation(to next: IslandShell, reduceMotion: Bool) -> Animation? {
        guard mode != next.mode || view != next.view else { return nil }
        return Motion.morph(from: size, to: next.size, reduceMotion)
    }
}

// MARK: - The island

/// The island itself: its black shape, what the shape reveals — a view, the
/// greeting, the drop's canvas, the closed island's right ear — the buddy on
/// top, and the bar that counts down to closing.
struct IslandContainer: View {
    var state: IslandState
    var fsm: IslandStateMachine? = nil
    @Environment(PomodoroEngine.self) private var pomodoro
    @Environment(SnapService.self) private var snap
    @Environment(FocusSession.self) private var focus
    @Environment(BoardStore.self) private var board
    @Environment(SlackSay.self) private var slackSay
    @Environment(TeamsSay.self) private var teamsSay
    @Environment(SlackInbox.self) private var slack
    @Environment(TeamsInbox.self) private var teams
    @Environment(InboxSay.self) private var inboxSay
    private var sources: RungSources {
        RungSources(focus: focus, engine: pomodoro, board: board, slackSay: slackSay, teamsSay: teamsSay,
                    slack: slack, teams: teams, inboxSay: inboxSay)
    }
    /// The drop's sequence, which the canvas draws from until it has faded.
    private let upload: UploadSequenceEngine = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The island as drawn. It follows `target` in `follow(_:)`, the morph's
    /// one driver: the controller, the shape, the buddy and the view change
    /// each used to bring an animation of their own, and disagreed.
    @State private var shell: IslandShell
    /// How many times the island has left the upload flow, so a fade that
    /// ends after a newer one began does not stop the engine under it.
    @State private var uploadExits = 0

    init(state: IslandState, fsm: IslandStateMachine? = nil) {
        self.state = state
        self.fsm = fsm
        _shell = State(initialValue: IslandShell(state))
    }

    /// What `IslandState` says the island should be.
    private var target: IslandShell { IslandShell(state) }

    /// The content is laid out this tall, the tallest view, and the shape
    /// shows as much of it as the view on screen has.
    static let contentHeight = IslandConst.viewLayouts.values.map(\.height).max() ?? IslandConst.read

    var body: some View {
        let size = shell.size
        let shape = IslandShape(width: size.width, height: size.height,
                                cornerRadius: shell.cornerRadius, topRadius: 0)

        // A file being dropped: the drop's canvas draws the whole sequence, from
        // the drag over the island to the choice of what to do with the file.
        // The engine stops once the canvas has faded out (`follow`).
        let uploadActive = shell.mode == .expanded && IslandShell.uploadFlow.contains(shell.view)
            && upload.isActive

        let greetingActive = shell.mode == .expanded && shell.view == .greeting

        return ZStack(alignment: .topLeading) {
            shape.fill(.black)

            // What the shape reveals: the open island's content and the
            // closed island's right ear.
            //
            // The content is laid out once, at the open island's width and
            // the view's own height, centred on the island. Framed to the
            // size being animated it was laid out again on every frame of
            // the morph, from the closed island to the open one, its text wrapping
            // differently as it went. The clip sits on this container, which
            // is always here, so it keeps following the shape while a branch
            // that has been removed fades out — and whatever is put in
            // appears where it will rest, uncovered as the shape reaches it.
            ZStack(alignment: .top) {
                if shell.mode == .expanded {
                    if greetingActive {
                        GreetingCanvasView(state: state)
                            .frame(width: IslandConst.momentWidth, height: IslandConst.viewLayouts[.greeting]!.height)
                            .transition(.opacity)
                    } else if uploadActive {
                        ZStack(alignment: .topLeading) {
                            UploadCanvasView(state: state)
                                .frame(width: IslandConst.expandedWidth)
                            // The tabs stay over the canvas, whose card starts
                            // just below them as every view's does.
                            IslandHeader(state: state)
                                .frame(width: IslandConst.expandedWidth, height: IslandContentView.headerHeight)
                                .offset(y: IslandContentView.topInset)
                        }
                        // The canvas comes and goes over the island's views
                        // on a fade of its own, whatever the shell is doing.
                        .transition(.opacity.animation(Motion.fade(reduceMotion)))
                    } else {
                        IslandContentView(state: state, view: shell.view)
                            .frame(width: IslandConst.expandedWidth, height: Self.contentHeight, alignment: .top)
                            .transition(.opacity)
                    }
                }

                ZStack {
                    if shell.mode == .compact {
                        // One thing at a time on the right: CompactRung picks it.
                        // A meeting draws nearer with no state changing, so the
                        // pick is re-read every half minute while closed.
                        TimelineView(.periodic(from: .now, by: 30)) { timeline in
                            let rung = CompactRung.pick(state.compactRungInputs(focusRunning: pomodoro.isRunning,
                                                                                parked: snap.shelf?.count ?? 0,
                                                                                now: timeline.date, from: sources))
                            // Right-aligned in the ear, 12 points in from the edge.
                            CompactNowSlot(rung: rung)
                                .padding(.trailing, IslandConst.earInset)
                                .frame(width: size.width, height: size.height, alignment: .trailing)
                                .transition(.opacity)
                                .animation(Motion.fade(reduceMotion), value: rung)
                        }
                    }
                }
                .animation(Motion.fade(reduceMotion), value: shell.mode == .compact)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)

            // Single BotPlacement — always alive in the view tree so it moves
            // from where it is (e.g. choose at 60,101) when the canvas goes.
            // Hidden during upload canvas or greeting (both draw their own buddy).
            // The fade is scoped to the opacity: on the whole view it would
            // take the buddy's move out of the shell's transaction.
            BotPlacement(state: state, mode: shell.mode, view: shell.view,
                         islandW: size.width, islandH: size.height)
                .animation(Motion.fade(reduceMotion)) { $0.opacity(uploadActive || greetingActive ? 0 : 1) }

            CountdownBar(state: state, fsm: fsm)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        // The focus timer's bubble, beside the closed island and outside its
        // shape: it never takes the rung.
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .leading) {
                if FocusBubble.shows(mode: shell.mode, focusRunning: pomodoro.isRunning) {
                    FocusBubbleSlot(state: state)
                        .transition(.opacity)
                }
            }
            .frame(height: size.height)
            .offset(x: size.width + FocusBubble.gap)
            .animation(Motion.fade(reduceMotion), value: FocusBubble.shows(mode: shell.mode, focusRunning: pomodoro.isRunning))
        }
        .onChange(of: target) { _, target in follow(target) }
        // Whatever changed between this view being made and its appearing.
        .onAppear { settle(on: target) }
    }

    /// Takes the island to what `IslandState` now says, in one transaction: the
    /// shape, the buddy and the content all read `shell`, so they move
    /// together, on the curve its change of size asks for.
    private func follow(_ next: IslandShell) {
        guard let animation = shell.animation(to: next, reduceMotion: reduceMotion) else {
            settle(on: next)
            return
        }
        // Out of the upload flow. The canvas draws from the engine until it
        // has faded, so the engine stops when the transaction is over:
        // stopped at once, the canvas snapped to its first frame on its way out.
        let leavesUpload = next.mode == .expanded && !IslandShell.uploadFlow.contains(next.view)
            && upload.isActive
        let exit = uploadExits + (leavesUpload ? 1 : 0)
        uploadExits = exit
        withAnimation(animation) {
            shell = next
        } completion: {
            // Not if the user is back in the flow, or left it again since.
            guard leavesUpload, exit == uploadExits, !IslandShell.uploadFlow.contains(shell.view) else { return }
            upload.deactivate()
        }
    }

    private func settle(on next: IslandShell) {
        guard next != shell else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { shell = next }
    }
}

// MARK: - The island's outline

/// The island's outline: rounded at the bottom, and at the top either rounded
/// too or flowing into the screen's edge through two concave ears.
@Animatable
struct IslandShape: Shape {
    var width: CGFloat
    var height: CGFloat
    /// The two bottom corners' radius.
    var cornerRadius: CGFloat
    /// Above 0, the top corners' radius; below 0, the ears' (`-topRadius`);
    /// 0, square — on its way from one to the other.
    var topRadius: CGFloat
    // animatableData is synthesized by @Animatable; it replaced a hand-written
    // 4-deep AnimatablePair nest with manual index unpacking.

    func path(in rect: CGRect) -> Path {
        let bottom = max(0, cornerRadius)
        var outline = Path()
        // Each corner a quarter turn from one angle to the next; Path draws
        // the straight edge between corners by itself.
        func corner(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ from: Double, _ to: Double) {
            outline.addArc(center: CGPoint(x: x, y: y), radius: radius,
                           startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        }
        if topRadius >= 0 {
            let top = min(topRadius, width / 2, height / 2)
            outline.move(to: CGPoint(x: top, y: 0))
            corner(width - top, top, top, 270, 0)
            corner(width - bottom, height - bottom, bottom, 0, 90)
            corner(bottom, height - bottom, bottom, 90, 180)
            corner(top, top, top, 180, 270)
        } else {
            // The ears hollow the top corners out, so the island meets the
            // screen's edge in a curve, as the notch does.
            let ear = -topRadius
            outline.move(to: .zero)
            corner(0, ear, ear, 270, 0)
            corner(width, ear, ear, 180, 270)
            corner(width - bottom, height - bottom, bottom, 0, 90)
            corner(bottom, height - bottom, bottom, 90, 180)
        }
        outline.closeSubpath()
        return outline
    }
}

// MARK: - The buddy on the island

/// The island's buddy, where the island's mode and view put it, with a glow
/// in its state's colour under it.
struct BotPlacement: View {
    var state: IslandState
    /// The mode and view the buddy is placed for. The island hands in the
    /// ones it is drawing (`IslandShell`), which change inside its one
    /// transaction; nil reads them off `IslandState`, for a snapshot.
    var mode: IslandMode? = nil
    var view: IslandView? = nil
    let islandW: CGFloat
    let islandH: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mode = mode ?? state.mode, view = view ?? state.view
        let (cx, cy, diameter, opacity) = botPosition(mode: mode, view: view, islandW: islandW, islandH: islandH, uploadProgress: state.uploadProgress)
        // The canvas is wider than the body, for its eyes, hands and halo,
        // and taller above it on the rail, for the hearts that rise.
        let canvasSize = diameter / 0.6, heartsRoom: CGFloat = 40
        let isUploading = view == .uploading
        // Under Reduce Motion the two buddies swap by fading, without the scale.
        let swap: AnyTransition = reduceMotion ? .opacity : .scale(scale: 0.01, anchor: .center).combined(with: .opacity)

        // The glow is drawn for the buddy on its rail and scaled to the
        // buddy's size, so it is under the buddy all the way through a morph.
        let glowFor = IslandConst.railDiameter
        // No glow in uploading mode — the tiny dot doesn't need it — nor for
        // a view that draws the buddy itself and gives it no size here.
        let glows = mode == .expanded && !isUploading && diameter > 0

        Group {
            // Always in the tree, and faded rather than removed: it goes
            // where the buddy goes, in the same transaction. Put in and taken
            // out with the mode, it appeared at the rail before the island
            // had grown that far and was left behind, outside the island,
            // when it closed.
            let glow = Self.glow(state.effectiveState)
            Circle()
                .fill(RadialGradient(stops: [.init(color: Color(hex: glow.hex), location: 0), .init(color: .clear, location: 0.62)],
                                     center: .center, startRadius: 0, endRadius: glowFor * 1.1))
                .frame(width: glowFor * 2.2, height: glowFor * 2.2)
                .blur(radius: 6)
                .opacity(glow.strength)
                // Before the scale and the position, so a new state fades
                // the glow's colour and never moves it.
                .animation(Motion.fade(reduceMotion), value: state.effectiveState)
                .scaleEffect(max(diameter / glowFor, 0.01))   // never a singular transform
                .opacity(glows ? 1 : 0)
                .position(x: cx, y: cy)

            if isUploading {
                // A dot riding the head of the upload bar, no room for hearts
                // above it. The bar runs from x 36 for 526 points, on
                // `UploadingView`'s clock.
                TimelineView(.animation) { clock in
                    let elapsed = state.uploadStartTime.map { clock.date.timeIntervalSince($0) } ?? 0
                    let x = 36 + 526 * UploadingView.progress(elapsed: elapsed, duration: state.uploadDuration)
                    BotCanvasView(state: state, particleOverhang: 0)
                        .frame(width: canvasSize, height: canvasSize)
                        .opacity(state.isDraggingBot || state.buddyIsOut ? 0 : opacity)
                        .position(x: x, y: cy)
                }
                .transition(swap)
            } else {
                // No animation of its own on where it is or how large: the
                // buddy moves in the island's transaction, on the shell's
                // curve. With the open spring attached here it overrode the
                // close, and overshot after the shell had stopped.
                // The room for hearts is above the body, so the canvas sits
                // half of it higher; the engine centres the body below it.
                BotCanvasView(state: state, particleOverhang: heartsRoom)
                    .frame(width: canvasSize, height: canvasSize + heartsRoom)
                    .opacity(state.isDraggingBot || state.buddyIsOut ? 0 : opacity)
                    .position(x: cx, y: cy - heartsRoom / 2)
                    .transition(swap)
            }
        }
        // Branch switch (uploading ↔ normal): the uploading dot pops out at
        // bar-end while the normal bot pops in at the choose position.
        .animation(Motion.pop(reduceMotion), value: isUploading)
        // Under Reduce Motion the buddy does not glide from one place to the
        // next (another height, the ear, the rail): it fades out where it was
        // and in where it goes, in the same transaction as the shell.
        .id(Self.place(mode: mode, y: cy, reduceMotion: reduceMotion))
        .transition(.opacity)
        // The pointer on the buddy — hover, slap, drag — is read by the
        // controller's event monitors, not SwiftUI.
        .allowsHitTesting(false)
    }

    /// What the buddy's identity follows: nothing with motion on, so it glides
    /// between places; its place under Reduce Motion, so a new one is a fade.
    nonisolated static func place(mode: IslandMode, y: CGFloat, reduceMotion: Bool) -> String {
        reduceMotion ? "\(mode.rawValue)-\(Int(y.rounded()))" : "glides"
    }

    /// The glow's colour for a state, and how strongly it shows: faint at
    /// rest, not at all while dizzy.
    static func glow(_ state: BotState) -> (hex: String, strength: Double) {
        switch state {
        case .working: (BotState.working.hex, 0.65)
        case .thinking: (BotState.thinking.hex, 0.65)
        case .searching: (BotState.searching.hex, 0.65)
        case .approval: (BotState.approval.hex, 0.65)
        case .error: (BotState.error.hex, 0.65)
        case .finished: (BotState.finished.hex, 0.65)
        case .ratelimit: ("#F59E0B", 0.65)
        case .idle, .sleeping: ("#FFFFFF", 0.15)
        case .dizzy: ("#FFFFFF", 0)
        case .question: ("#FFFFFF", 0.65)
        }
    }
}

/// Where the buddy goes for a mode and view: its centre from the island's
/// top-left, its body's diameter, and its opacity. Hidden it is a faded dot
/// behind the notch; closed, in the left ear; open, on the rail —
/// centred under the header at the view's height — unless the view places it.
func botPosition(mode: IslandMode, view: IslandView, islandW: CGFloat, islandH: CGFloat, uploadProgress: Double) -> (CGFloat, CGFloat, CGFloat, Double) {
    switch mode {
    case .hidden: return (46, 16, 6, 0)
    case .compact: return (IslandConst.earInset + 10, 16, 20, 1)
    case .expanded:
        let layout = IslandConst.viewLayouts[view]!
        guard let bot = layout.bot else {
            let rail = IslandConst.rail(height: layout.height)
            return (rail.x, rail.y, IslandConst.railDiameter, 1)
        }
        // Uploading: the buddy is a dot riding the leading edge of the progress
        // fill. Bar in the canvas's coords: left=36, width=526; the canvas
        // is centred in the island.
        if view == .uploading { return (IslandConst.momentInset + 36 + CGFloat(uploadProgress) * 526, bot.y, bot.diameter, 1) }
        return (bot.x, bot.y, bot.diameter, 1)
    }
}

// MARK: - The countdown to closing

/// The thin bar along the open island's bottom edge that runs out as the
/// island is about to close by itself.
///
/// It follows the state machine's own deadline (`homeCollapseDue`), so it
/// reaches nothing at the moment the island closes. It used to count from
/// `IslandState.lastActivity`, which is only set when the island opens — not what
/// the collapse counts from, which starts when the pointer leaves — and to
/// redraw from a 0.1 s timer, in steps. Now each deadline is one linear
/// animation of the bar's scale.
struct CountdownBar: View {
    var state: IslandState
    /// Knows when the open island is due to close. Nil shows no bar.
    var fsm: IslandStateMachine?
    @State private var run: Run?

    /// The bar at its longest.
    static let width: CGFloat = 160

    /// One run of the bar: from this much of its width down to nothing, in
    /// this long. `id` tells one deadline's run from the next.
    struct Run: Equatable {
        var id: UInt64
        var from: CGFloat
        var duration: TimeInterval
    }

    /// What the bar waits for: a deadline, and the auto-close it is a part of.
    private struct Pending: Equatable {
        var due: DispatchTime?
        var autoClose: TimeInterval
    }

    var body: some View {
        // Only an island that can show the bar reads the deadline at all.
        let counts = Self.counts(mode: state.mode, pinned: state.isPinned, autoClose: state.autoCloseInterval)
        let pending = Pending(due: counts ? fsm?.homeCollapseDue : nil, autoClose: state.autoCloseInterval)
        return ZStack {
            if let run { CountdownFill(run: run).id(run.id) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // Once per deadline: no timer ticking, no clock per frame. The wait
        // before the bar shows is one sleep, which a new deadline cancels.
        .task(id: pending) {
            run = nil
            guard let due = pending.due else { return }
            if let wait = Self.plan(remaining: Self.seconds(until: due), autoClose: pending.autoClose)?.wait, wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
            }
            // Planned again after the wait, from the time that is really
            // left: the bar must end with the island, not a sleep's slack later.
            guard let plan = Self.plan(remaining: Self.seconds(until: due), autoClose: pending.autoClose) else { return }
            run = Run(id: due.uptimeNanoseconds, from: plan.from, duration: plan.duration)
        }
    }

    /// Whether there is a countdown to show: only an open, unpinned island
    /// that closes by itself has one.
    nonisolated static func counts(mode: IslandMode, pinned: Bool, autoClose: TimeInterval) -> Bool {
        mode == .expanded && !pinned && autoClose > 0
    }

    /// The bar for a close `remaining` seconds away: how long before it
    /// shows, how full it starts and how long it takes to empty.
    ///
    /// It only shows through the last stretch of the wait — ten seconds, or
    /// 60 % of a shorter auto-close — and is full when that stretch begins,
    /// as in the prototype. Nil when the close is already due.
    nonisolated static func plan(remaining: TimeInterval, autoClose: TimeInterval)
        -> (wait: TimeInterval, from: CGFloat, duration: TimeInterval)? {
        let window = min(10.0, autoClose * 0.6)
        guard remaining > 0, window > 0 else { return nil }
        if remaining >= window { return (remaining - window, 1, window) }
        return (0, CGFloat(remaining / window), remaining)
    }

    nonisolated static func seconds(until due: DispatchTime, from now: DispatchTime = .now()) -> TimeInterval {
        due > now ? TimeInterval(due.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000 : 0
    }
}

/// One run of the bar. Its own view, made anew for each run, so it is drawn
/// once at its starting length before the animation takes it to nothing.
private struct CountdownFill: View {
    let run: CountdownBar.Run
    @State private var fill: CGFloat

    init(run: CountdownBar.Run) {
        self.run = run
        _fill = State(initialValue: run.from)
    }

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.35))
            .frame(width: CountdownBar.width, height: 2)
            .cornerRadius(2)
            .scaleEffect(x: fill, anchor: .center)
            // Linear, and not a `Motion` token: the bar is a clock, and runs
            // out at the rate the time does.
            .onAppear { withAnimation(.linear(duration: run.duration)) { fill = 0 } }
    }
}

// MARK: - Island content: the tabs over the view

struct IslandContentView: View {
    var state: IslandState
    /// The view to show. The island hands in the one it is drawing
    /// (`IslandShell`); nil reads it off `IslandState`.
    var view: IslandView? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let topInset: CGFloat = 8
    static let headerHeight: CGFloat = 34
    static let bottomInset: CGFloat = 10
    /// The views' inset from the island's sides.
    static let sideInset: CGFloat = 10
    /// What the header and the insets take of an island's height; the rest
    /// is the view's.
    static let chrome = topInset + headerHeight + bottomInset

    /// Whether the tabs show over `view`. The dizzy buddy has the island to
    /// itself; the snapping palette, Fill the rest and the parked shelf draw
    /// a header of their own in their place.
    static func showsHeader(_ view: IslandView) -> Bool {
        ![.confused, .snapping, .snapFill, .parked].contains(view)
    }

    var body: some View {
        let view = view ?? state.view
        let header = Self.showsHeader(view)
        VStack(spacing: 0) {
            IslandHeader(state: state)
                .frame(height: Self.headerHeight)
                .opacity(header ? 1 : 0)
                .allowsHitTesting(header)
                .animation(Motion.fade(reduceMotion), value: header)

            // From the top: each view is as tall as its own layout says,
            // whatever height the content is given (`IslandViewStack`).
            IslandViewStack(view: view, state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, Self.sideInset)
        }
        .padding(.top, Self.topInset)
        .padding(.bottom, Self.bottomInset)
        .foregroundColor(Color(hex: "#F3F7FC"))
    }
}

extension EnvironmentValues {
    /// A test gives the stack a delay of its own, so it need not wait out the real fade.
    @Entry var islandUnmountDelay: TimeInterval?
}

/// The island's views, under the header: the one showing and, while it fades
/// out, the one it replaced (`IslandMount`).
struct IslandViewStack: View {
    /// The view to show.
    let view: IslandView
    var state: IslandState
    /// What is in the tree. Held here and moved by `onChange`, not read off
    /// `view`, so the one on its way out stays the same view — its scroll
    /// and its fields with it — until its fade is over.
    @State private var mount: IslandMount
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.islandUnmountDelay) private var unmountDelayOverride

    /// The leaving view stays mounted for its fade (`Motion.contentLeave`)
    /// and a beat more: an ease-in is at its steepest when it ends, and a
    /// timer a frame early would cut it there.
    static func unmountDelay(reduceMotion: Bool) -> TimeInterval {
        Motion.contentLeave(reduceMotion) + 0.05
    }

    /// Views that are read, not glanced at, and fill their island: the
    /// session, Sessions and Inbox panels left on the card's height rendered
    /// as a small card floating in an otherwise empty island. The snapping
    /// palette and Fill the rest draw over the whole island from constants
    /// (`SnapPaletteGeometry`), so they need their view where the island's
    /// own constants put it — and the parked shelf, in Fill's row. Ask's
    /// four choices, or a plan's lines and buttons, take the whole read height.
    static let fills: Set<IslandView> = [.prompt, .conversation, .mail, .session, .sessionDone, .claude, .inbox, .snapping, .snapFill, .parked,
                                         .ask, .plan, .capture]
    /// The height of every other view's card.
    static let cardHeight: CGFloat = 98

    /// How tall a view is under the header: its island's height
    /// (`IslandConst.viewLayouts`) less the header and the insets.
    static func height(of view: IslandView) -> CGFloat {
        (IslandConst.viewLayouts[view]?.height ?? IslandConst.glance) - IslandContentView.chrome
    }

    /// The animation a mounted view takes to being shown or hidden. One the
    /// user came back to while it was still leaving does not wait.
    static func animation(shown: Bool, cameBack: Bool, reduceMotion: Bool) -> Animation {
        shown ? Motion.contentIn(reduceMotion, waits: !cameBack) : Motion.contentOut(reduceMotion)
    }

    init(view: IslandView, state: IslandState) {
        self.view = view
        self.state = state
        _mount = State(initialValue: IslandMount(showing: view))
    }

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(mount.views, id: \.self) { v in
                // A view mounted while another leaves came from a tab change,
                // and arrives; the one an open starts on is simply there.
                // A slot drawing two cases (the chat, fresh or going) takes
                // the height of the case it shows.
                MountedIslandView(view: v, sized: v == IslandMount.slot(view) ? view : v, isActive: v == mount.active,
                                  arrives: mount.leaving != nil, cameBack: mount.cameBack, state: state)
            }
        }
        .onChange(of: view) { _, view in
            var next = mount
            next.show(view, arrivalsWait: !reduceMotion)
            if next != mount { mount = next }
        }
        .task(id: mount) {
            guard mount.leaving != nil else { return }
            try? await Task.sleep(for: .seconds(unmountDelayOverride ?? Self.unmountDelay(reduceMotion: reduceMotion)))
            if !Task.isCancelled { mount.settle() }
        }
    }
}

/// One mounted view, shown or faded. Arriving and leaving are moves between
/// those two states, as they were when every view stayed mounted and only its
/// opacity changed.
private struct MountedIslandView: View {
    let view: IslandView
    /// The case whose height it takes: the chat's conversation, in the chat's slot.
    let sized: IslandView
    let isActive: Bool
    /// The user went back to this view while it was leaving.
    let cameBack: Bool
    var state: IslandState
    /// False for a view a tab change mounted, until it has appeared: it
    /// needs a faded state to arrive from.
    @State private var hasAppeared: Bool
    /// The case it was sized by while shown: leaving, it keeps that height
    /// through its fade instead of taking the slot's other.
    @State private var heldSize: IslandView?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(view: IslandView, sized: IslandView, isActive: Bool, arrives: Bool, cameBack: Bool, state: IslandState) {
        self.view = view
        self.sized = sized
        self.isActive = isActive
        self.cameBack = cameBack
        self.state = state
        _hasAppeared = State(initialValue: !arrives)
    }

    var body: some View {
        let shown = isActive && hasAppeared
        // Laid out once, at its own height, from the moment it is mounted to
        // the end of its fade. It used to take whatever height the island
        // had, so going from Home to a session it was laid out again on
        // every frame of the island growing, and a view leaving shrank back
        // to the card's height as it faded. The shape reveals it instead.
        let own = IslandViewStack.height(of: isActive ? sized : (heldSize ?? sized))
        IslandViewContent(view: view, state: state)
            .frame(maxWidth: .infinity)
            .frame(height: IslandViewStack.fills.contains(view) ? own : IslandViewStack.cardHeight)
            .frame(height: own)
            // The chat's slot, fresh to going: its new height at once, not
            // over the morph's frames, each of which laid the chat out again.
            // The island's shape reveals it.
            .transaction(value: own) { $0.animation = nil }
            .onChange(of: sized, initial: true) { _, size in if isActive { heldSize = size } }
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : Motion.scale(0.97, reduceMotion))
            .allowsHitTesting(isActive)
            .animation(IslandViewStack.animation(shown: shown, cameBack: cameBack, reduceMotion: reduceMotion),
                       value: shown)
            // Mounted and unmounted while faded out: nothing to animate.
            .transition(.identity)
            .onAppear { hasAppeared = true }
    }
}

/// The focus timer's bubble as the island hangs it: it reads the engine's
/// 1 Hz display itself, so each second redraws the bubble alone — read in
/// `IslandContainer`'s body, it re-ran the whole island and the rung's pick
/// every second of a focus.
struct FocusBubbleSlot: View {
    var state: IslandState
    @Environment(PomodoroEngine.self) private var engine

    var body: some View {
        FocusBubbleView(display: engine.display, phase: engine.phase, note: state.focusBubbleNote)
    }
}
