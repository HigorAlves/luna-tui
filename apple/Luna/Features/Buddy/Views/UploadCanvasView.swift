import SwiftUI
import AppKit
import BuddyEngine
import LunaDesign

/// The whole open island, 640 × 176, while a file is dropped: the card, the
/// drop zone, the bar, the choices and the buddy, drawn from
/// `UploadSequenceEngine`'s timeline in one canvas. The tabs are laid over it.
struct UploadCanvasView: View {
    typealias Frame = UploadSequenceEngine.Frame

    var state: IslandState
    /// The buddy's file drop, playing.
    @State private var moments = DropMomentHolder()

    private var engine: UploadSequenceEngine { .shared }
    private static let size = CGSize(width: 640, height: 176)
    private static let card = DropScene.card

    var body: some View {
        TimelineView(.animation) { clock in
            let f = engine.frame(at: clock.date)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in draw(f, in: context, at: clock.date.timeIntervalSinceReferenceDate) }
                // The choices are real buttons, invisible, over where the canvas draws them.
                if f.choicesAlpha > 0 { choiceButtons(f) }
            }
            .frame(width: Self.size.width, height: Self.size.height)
        }
        .onChange(of: state.droppedFile?.url) { _, url in showIcon(of: url) }
        .onAppear {
            MomentFile.icon = nil
            showIcon(of: state.droppedFile?.url)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// The Finder's icon for the file, which the buddy's moment carries.
    private func showIcon(of url: URL?) {
        guard let url else { return }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 64, height: 64)
        MomentFile.icon = icon
    }

    /// The choices after a drop, the same list the SwiftUI fallback offers.
    private var choices: [DropChoice] {
        DropChoice.options(session: state.dropTargetSession?.name, buddy: state.buddySettings.buddy)
    }

    private func choiceButtons(_ f: Frame) -> some View {
        let places = DropChoice.layout(choices)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(zip(choices, places).enumerated()), id: \.offset) { _, pair in
                let (choice, place) = pair
                Button { FileDropHandler.perform(choice, state: state) } label: {
                    Color.clear.contentShape(.rect)
                }
                .buttonStyle(.plain)
                .frame(width: place.width, height: place.height)
                .position(x: place.midX, y: place.midY)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .opacity(f.choicesAlpha)
        .allowsHitTesting(f.choicesAlpha > 0.5)
    }

    // MARK: - Drawing

    private func draw(_ f: Frame, in context: GraphicsContext, at wallTime: Double) {
        context.fill(Path(CGRect(origin: .zero, size: Self.size)), with: .color(.black))
        let cardShape = roundedRect(Self.card, r: DropScene.cardRadius)
        var card = context
        card.clip(to: cardShape)
        card.fill(Path(Self.card), with: .color(Color(hex: "#0D1013")))
        if f.greenWash > 0 { drawGlow(f.greenWash, in: card) }
        if f.zoneAlpha > 0 {
            drawZone(f, in: context, at: wallTime)
            if f.wordsAlpha > 0 { drawWords(f, in: context) }
        }
        if f.barAlpha > 0 || f.barReveal > 0 { drawBar(f, in: context) }
        if f.choicesAlpha > 0 { drawChoices(f, in: context) }
        drawBuddy(ctx: context, f: f, cardPath: cardShape)
    }

    /// Green light rising from the card's bottom edge.
    private func drawGlow(_ strength: Double, in context: GraphicsContext) {
        let green = Color(red: 0.157, green: 0.831, blue: 0.510)
        let glow = Gradient(stops: [.init(color: green.opacity(strength * 0.90), location: 0),
                                    .init(color: green.opacity(strength * 0.30), location: 0.55),
                                    .init(color: green.opacity(0), location: 1)])
        context.fill(Path(Self.card), with: .radialGradient(glow, center: CGPoint(x: Self.card.midX, y: Self.card.maxY),
                                                             startRadius: 0, endRadius: Self.card.height * 1.5))
    }

    /// The card's dashed edge, marching at 20 points a second; green while a file is over it.
    private func drawZone(_ f: Frame, in context: GraphicsContext, at wallTime: Double) {
        var zone = context
        zone.opacity = f.zoneAlpha
        let ink = f.zoneLit ? Color(red: 0.204, green: 0.831, blue: 0.600).opacity(0.55) : .white.opacity(0.14)
        zone.stroke(roundedRect(Self.card.insetBy(dx: 0.75, dy: 0.75), r: DropScene.cardRadius - 0.5), with: .color(ink),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5], dashPhase: CGFloat(wallTime * 20)))
    }

    /// "Drop your files here" and four chips of what it takes.
    private func drawWords(_ f: Frame, in context: GraphicsContext) {
        var words = context
        words.opacity = f.wordsAlpha
        let at = DropScene.words
        words.draw(Text("Drop your files here").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(hex: "#D4D8DD")),
                   at: CGPoint(x: at.x, y: at.y - 4), anchor: .leading)
        var left = at.x
        for kind in ["PDF", "Images", "Code", "Docs"] {
            // About 6.5 points a letter, and 8 either side.
            let width = 6.5 * Double(kind.count) + 16
            words.fill(roundedRect(CGRect(x: left, y: at.y + 9, width: width, height: 18), r: 9), with: .color(.white.opacity(0.07)))
            words.draw(Text(kind).font(.system(size: 11, weight: .medium)).foregroundStyle(Color(hex: "#B9BDC4")),
                       at: CGPoint(x: left + 8, y: at.y + 18), anchor: .leading)
            left += width + 6
        }
    }

    /// What is going up and how far: the name and a percentage — a tick at
    /// the end — over a track that slides open, a fill and its glowing head.
    private func drawBar(_ f: Frame, in context: GraphicsContext) {
        var bar = context
        bar.opacity = max(f.barAlpha, 0.001)
        let (start, end, y) = DropScene.bar
        let grey = Color(hex: "#AEB1B6")
        bar.draw(Text("Uploading \(state.droppedFile?.name ?? "file")").font(.system(size: 12.5, weight: .medium)).foregroundStyle(grey),
                 at: CGPoint(x: start, y: y - 30), anchor: .leading)
        if f.check > 0 {
            drawTick(scale: f.check, at: CGPoint(x: end - 8, y: y - 30), in: bar)
        } else {
            bar.draw(Text("\(Int(f.progress * 100)) %").font(.system(size: 12.5, weight: .medium).monospacedDigit()).foregroundStyle(grey),
                     at: CGPoint(x: end, y: y - 30), anchor: .trailing)
        }
        let track = (end - start) * f.barReveal
        if track > 0 {
            bar.fill(roundedRect(CGRect(x: start, y: y - 3, width: track, height: 6), r: 3), with: .color(.white.opacity(0.08)))
        }
        let head = start + (end - start) * f.progress
        guard head > start + 1 else { return }
        // It flashes a lighter green as it completes.
        let tip = Color(red: 0.204 + 0.227 * f.flash, green: 0.827 + 0.079 * f.flash, blue: 0.600 + 0.118 * f.flash)
        bar.fill(roundedRect(CGRect(x: start, y: y - 3, width: head - start, height: 6), r: 3),
                 with: .linearGradient(Gradient(colors: [Color(hex: "#309564"), tip]),
                                       startPoint: CGPoint(x: start, y: 0), endPoint: CGPoint(x: head, y: 0)))
        guard f.progress > 0.01, f.progress < 1 else { return }
        // The head's glow trails further the faster the bar is moving.
        let speed = (DropScene.progress(at: f.t + 0.01, from: DropScene.progressStarts, to: f.progressEnds) - f.progress) / 0.01
        let trail = min(34, max(8, 8 + 40 * speed))
        var glow = bar
        glow.addFilter(.blur(radius: 3))
        glow.fill(roundedRect(CGRect(x: head - trail, y: y - 4, width: trail, height: 8), r: 4),
                  with: .linearGradient(Gradient(colors: [Color(red: 0.204, green: 0.831, blue: 0.600, opacity: 0),
                                                          Color(red: 0.431, green: 0.906, blue: 0.718, opacity: 0.6)]),
                                        startPoint: CGPoint(x: head - trail, y: 0), endPoint: CGPoint(x: head, y: 0)))
    }

    /// A green disc with a dark tick, grown in by `scale`.
    private func drawTick(scale: Double, at centre: CGPoint, in context: GraphicsContext) {
        var tick = context
        tick.translateBy(x: centre.x, y: centre.y)
        tick.scaleBy(x: scale, y: scale)
        tick.fill(Path(ellipseIn: CGRect(x: -8, y: -8, width: 16, height: 16)), with: .color(Color(hex: BotState.finished.hex)))
        tick.stroke(Path { $0.addLines([CGPoint(x: -3.6, y: 0.2), CGPoint(x: -1, y: 2.8), CGPoint(x: 3.8, y: -2.6)]) },
                    with: .color(Color(red: 0.027, green: 0.075, blue: 0.055)),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    /// "report.pdf is ready." and the choices, rising 4 points as they fade in.
    private func drawChoices(_ f: Frame, in context: GraphicsContext) {
        var choose = context
        choose.opacity = f.choicesAlpha
        choose.translateBy(x: 0, y: (1 - f.choicesAlpha) * 4)
        choose.draw(Text("\(state.droppedFile?.name ?? "file") is ready.").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F3F7FC")), at: CGPoint(x: 114, y: 80), anchor: .leading)
        choose.draw(Text("What do you want to do with it?").font(.system(size: 12.5)).foregroundStyle(Color(hex: "#9398A1")),
                    at: CGPoint(x: 114, y: 100), anchor: .leading)
        // The first is the one a click on the drop zone's first chip promised: filled.
        for (index, (choice, place)) in zip(choices, DropChoice.layout(choices)).enumerated() {
            let first = index == 0
            choose.fill(roundedRect(place, r: 13), with: .color(first ? Color(hex: "#F3F7FC") : .white.opacity(0.09)))
            choose.draw(Text(choice.label).font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(first ? Color(red: 0.043, green: 0.047, blue: 0.055) : Color(hex: "#F1F2F4")),
                        at: CGPoint(x: place.midX, y: place.midY), anchor: .center)
        }
    }

    // MARK: - The buddy

    /// Before the drop the buddy follows the file; on the drop it and the file
    /// glide back to the rest spot, then its moment plays (DropMoments).
    private func drawBuddy(ctx: GraphicsContext, f: Frame, cardPath: Path) {
        let id = state.buddySettings.buddy
        let player = moments.player(for: id, upload: CGFloat(engine.uploadDuration), settings: state.buddySettings)
        let m = player.moment, tm = engine.momentTime(f.t), T = moments.times
        let glide = CGFloat(DropScene.drop + DropScene.glide)

        guard engine.isDropped else {
            var p = MomentPose(x: f.buddy.x, y: f.buddy.y + f.hop, s: DropMoments.size, rot: f.tilt,
                               look: f.look, eye: f.caught ? .wide : nil)
            m.approach?(&p, CGFloat(f.t), f.caught)
            player.idle(p)
            player.draw(ctx, p)
            // The file under the pointer, a little see-through.
            var file = ctx
            file.opacity = 0.92
            mDoc(file, f.cursor.x, f.cursor.y + 14)
            return
        }
        if CGFloat(f.t) < glide {
            let k = Ease.inOut(mSeg(CGFloat(f.t), CGFloat(DropScene.drop), glide)), b = engine.dropBuddy, c = engine.dropCursor
            let p = MomentPose(x: mLerp(b.x, DropMoments.rest.x, k), y: mLerp(b.y, DropMoments.rest.y, k), s: DropMoments.size, look: CGPoint(x: 0, y: -0.5))
            player.idle(p)
            player.draw(ctx, p)
            mDoc(ctx, mLerp(c.x, DropMoments.held.x, k), mLerp(c.y + 14, DropMoments.held.y, k))
            return
        }
        if !moments.started { player.start(at: T.drop); moments.started = true }
        player.advance(to: tm)
        if let back = m.back { var b = ctx; b.clip(to: cardPath); back(b, tm) }
        let p = DropMoments.pose(m, t: tm, T)
        player.draw(ctx, p)
        m.front?(ctx, tm, p)
    }
}

/// A rounded rectangle whose radius never exceeds half its shorter side.
func roundedRect(_ rect: CGRect, r radius: Double) -> Path {
    let corner = max(0, min(radius, rect.width / 2, rect.height / 2))
    return Path(roundedRect: rect, cornerSize: CGSize(width: corner, height: corner))
}

/// Keeps one file drop's player: rebuilt when the buddy or the upload's
/// length changes before the drop, never once its moment has started.
@MainActor
final class DropMomentHolder {
    private var current: MomentPlayer?
    private var key: (BuddyID, CGFloat)?
    private(set) var times = DropTimes(upload: 2.4)
    var started = false

    func player(for id: BuddyID, upload: CGFloat, settings: BuddySettings) -> MomentPlayer {
        if let current, started || (key?.0 == id && key?.1 == upload) { return current }
        times = DropTimes(upload: upload)
        let p = MomentPlayer(buddy: id, moment: DropMoments.moment(id, times), settings: settings)
        current = p; key = (id, upload)
        return p
    }
}
