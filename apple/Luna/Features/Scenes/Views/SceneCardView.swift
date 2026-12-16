import SwiftUI
import LunaDesign
import AppKit

/// The message card: what a buddy says when it has something to say.
/// Luna's own surface (the island's near-black), the source with its icon and
/// accent, the message typing itself in, two answers, and a countdown line
/// that pauses while the pointer is on the card. It opens from its tail, next
/// to the buddy, and follows it. Ported from `buddy-scenes.html`.
struct SceneCardView: View {
    let card: SceneCard
    let director: SceneDirector
    /// The global top-left point of the screen this view covers.
    let origin: CGPoint

    static let width: CGFloat = 284
    static let pad: CGFloat = 16
    static let textFont = NSFont.systemFont(ofSize: 13.5, weight: .medium)

    /// The card's height for its message.
    static func height(for text: String) -> CGFloat {
        let r = (text as NSString).boundingRect(with: CGSize(width: width - pad * 2, height: 1000),
                                                options: [.usesLineFragmentOrigin], attributes: [.font: textFont])
        let lines = max(1, (r.height / 19).rounded(.up))
        return pad + 22 + 10 + lines * 19 + 14 + 30 + pad
    }

    /// Where the card goes this frame: beside the buddy's head, on
    /// whichever side has room, eased after it. `bounds` is the display it is on.
    @MainActor
    static func layout(_ c: SceneCard, actor a: SceneActor, bounds: CGRect, dt: CGFloat = 1.0 / 60) {
        let W = width, H = c.height
        let head = CGPoint(x: a.x, y: a.y - a.size * 0.12), rad = a.size * 0.5 + 14
        let side: CGFloat = head.x + rad + W < bounds.maxX - 8 ? 1 : -1
        let tx = side > 0 ? head.x + rad : head.x - rad - W
        let ty = min(max(head.y - 38, bounds.minY + 8), bounds.maxY - H - 8)
        // A fifth of the way each sixtieth of a second, however long the frame.
        let k = 1 - pow(0.8, dt * 60)
        let x0: CGFloat, y0: CGFloat
        if let f = c.frame, c.side == side { x0 = f.minX + (tx - f.minX) * k; y0 = f.minY + (ty - f.minY) * k } else { x0 = tx; y0 = ty }
        c.side = side
        c.frame = CGRect(x: x0, y: y0, width: W, height: H)
        c.tip = CGPoint(x: side > 0 ? x0 : x0 + W, y: min(max(head.y, y0 + 20), y0 + H - 20))
    }

    var body: some View {
        if let f = card.frame {
            let k = card.openness, ev = card.event, acc = RGB(hex: ev.accent)
            let onAcc: Color = acc.luminance > 0.55 ? Color(hex: "#14161C") : .white
            let tip = CGPoint(x: card.tip.x - f.minX, y: card.tip.y - f.minY)
            ZStack(alignment: .topLeading) {
                CardShape(tip: tip, side: card.side)
                    .fill(Color(hex: "#14161C"))
                    .shadow(color: .black.opacity(0.5), radius: 15, y: 12)
                RoundedRectangle(cornerRadius: 18)
                    .fill(RadialGradient(colors: [acc.color(0.16), acc.color(0)], center: UnitPoint(x: 30 / f.width, y: 0),
                                         startRadius: 0, endRadius: f.width * 0.9))
                RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                content(ev, acc: acc, onAcc: onAcc, size: f.size)
            }
            .frame(width: f.width, height: f.height, alignment: .topLeading)
            .scaleEffect(0.82 + 0.18 * k, anchor: UnitPoint(x: tip.x / f.width, y: tip.y / f.height))
            .opacity(min(1, k * 1.4))
            .position(x: f.midX - origin.x, y: f.midY - origin.y)
            .allowsHitTesting(k > 0.9)
        }
    }

    @ViewBuilder
    private func content(_ ev: SceneEvent, acc: RGB, onAcc: Color, size: CGSize) -> some View {
        let pad = Self.pad
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Canvas { ctx, sz in drawSceneIcon(ctx, ev.icon, sz.width / 2, sz.height / 2, 14, onAcc) }
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 7).fill(LinearGradient(colors: [acc.mix(RGB(1, 1, 1), 0.25).color(), acc.color()],
                                                                                      startPoint: .top, endPoint: .bottom)))
                Text(ev.source.uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(0.77)
                    .foregroundStyle(acc.mix(RGB(1, 1, 1), 0.35).color())
                Spacer(minLength: 4)
                Text("now").font(.system(size: 11, weight: .medium)).foregroundStyle(Color(hex: "#6B7280"))
                CloseButton { director.answer("dismiss") }
            }
            .frame(height: 22)
            Text(typed(ev.text))
                .font(Font(Self.textFont))
                .foregroundStyle(Color(hex: "#E8EAF0"))
                .lineSpacing(2.5)
                .frame(width: size.width - pad * 2, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                ForEach(Array(ev.actions.enumerated()), id: \.offset) { i, label in
                    AnswerButton(label: label, primary: i == 0, accent: acc, onAccent: onAcc) { director.answer(label) }
                }
            }
        }
        .padding(pad)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .overlay(alignment: .bottomLeading) {
            let left = 1 - min(1, max(0, card.t / card.life))
            Capsule().fill(acc.color(card.hover ? 0.35 : 0.75))
                .frame(width: max(0, (size.width - 36) * left), height: 2.5)
                .padding(.leading, 18).padding(.bottom, 3.75)
        }
    }

    /// The message so far: it types itself in after a short beat.
    private func typed(_ text: String) -> String {
        String(text.prefix(Int(max(0, card.age - 0.25) * 60)))
    }
}

/// The card's body and its tail, one shape so they share one shadow.
private struct CardShape: Shape {
    let tip: CGPoint
    let side: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: 18)
        var tail = Path()
        tail.move(to: CGPoint(x: tip.x, y: tip.y - 9))
        tail.addQuadCurve(to: CGPoint(x: tip.x - side * 11, y: tip.y + 1), control: CGPoint(x: tip.x - side * 4, y: tip.y - 2))
        tail.addQuadCurve(to: CGPoint(x: tip.x, y: tip.y + 9), control: CGPoint(x: tip.x - side * 4, y: tip.y + 5))
        tail.closeSubpath()
        p.addPath(tail)
        return p
    }
}

private struct CloseButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(hover ? Color(hex: "#E8EAF0") : Color(hex: "#6B7280"))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.white.opacity(hover ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("Dismiss")
    }
}

private struct AnswerButton: View {
    let label: String
    let primary: Bool
    let accent: RGB
    let onAccent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(primary ? onAccent : Color(hex: "#C9CFDB"))
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background {
                    if primary {
                        Capsule().fill((hover ? accent.mix(RGB(1, 1, 1), 0.15) : accent).color())
                    } else {
                        Capsule().fill(Color.white.opacity(hover ? 0.12 : 0.06))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
