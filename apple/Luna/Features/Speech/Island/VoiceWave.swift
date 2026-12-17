import AppKit
import LunaDesign
import SwiftUI

/// The voice while a take records: a row of bars swelling from the middle
/// with its loudness. Core Animation moves them between levels, in the
/// window server, so the wave stays fluid however seldom the microphone
/// reports and costs the app no frames. Reduce Motion sets them without motion.
struct VoiceWave: NSViewRepresentable {
    /// 0…1, already eased (`VoiceLevel`).
    let level: Float
    /// The bars' colour: white on the notch's black, the theme's accent on a window.
    var tint: NSColor = .white

    nonisolated static let count = 27
    nonisolated static let minHeight: CGFloat = 3
    nonisolated static let barWidth: CGFloat = 3.5
    nonisolated static let spacing: CGFloat = 3.5
    /// The row's own width: every bar and the gaps between them.
    nonisolated static let width: CGFloat = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing

    func makeNSView(context: Context) -> VoiceWaveView {
        let view = VoiceWaveView()
        view.holdsStill = context.environment.accessibilityReduceMotion
        view.tint = tint
        return view
    }

    func updateNSView(_ view: VoiceWaveView, context: Context) {
        view.holdsStill = context.environment.accessibilityReduceMotion
        if view.tint != tint { view.tint = tint }
        view.show(level)
    }

    /// Each bar's height for `level`: the middle tallest, the edges a ripple,
    /// each bar a little apart from its neighbours so the wave looks alive.
    nonisolated static func heights(level: Float, count: Int, phase: Double, maxHeight: CGFloat) -> [CGFloat] {
        (0..<count).map { i in
            let x = count > 1 ? Double(i) / Double(count - 1) : 0.5
            let shape = exp(-pow((x - 0.5) / 0.3, 2))
            let ripple = 0.72 + 0.28 * sin(phase + Double(i) * 0.9)
            let reach = Double(maxHeight - minHeight) * Double(max(0, min(1, level))) * shape * ripple
            return min(maxHeight, minHeight + CGFloat(reach))
        }
    }
}

final class VoiceWaveView: NSView {
    private(set) var bars: [CALayer] = []
    var holdsStill = false
    /// The bars' colour; changing it repaints them in place.
    var tint: NSColor = .white { didSet { paint() } }
    private var phase: Double = 0
    private var level: Float = 0
    private var lastShown: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: VoiceWave.width, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        guard let layer else { return }
        if bars.count != VoiceWave.count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = (0..<VoiceWave.count).map { _ in
                let bar = CALayer()
                bar.cornerRadius = VoiceWave.barWidth / 2
                bar.bounds = CGRect(x: 0, y: 0, width: VoiceWave.barWidth, height: VoiceWave.minHeight)
                layer.addSublayer(bar)
                return bar
            }
            paint()
        }
        let total = intrinsicContentSize.width
        let start = (bounds.width - total) / 2 + VoiceWave.barWidth / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.position = CGPoint(x: start + CGFloat(i) * (VoiceWave.barWidth + VoiceWave.spacing), y: bounds.midY)
        }
        CATransaction.commit()
        show(level)
    }

    /// Each bar in the tint, the middle a little brighter, as the voice's centre.
    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let x = bars.count > 1 ? Double(i) / Double(bars.count - 1) : 0.5
            let alpha = 0.55 + 0.4 * exp(-pow((x - 0.5) / 0.3, 2))
            bar.backgroundColor = tint.withAlphaComponent(alpha).cgColor
        }
        CATransaction.commit()
    }

    /// Moves every bar to `level`, from wherever it is on screen now: each new
    /// level picks the motion up mid-flight instead of jumping.
    func show(_ level: Float) {
        self.level = level
        guard !bars.isEmpty else { return }
        let now = CACurrentMediaTime()
        // The motion lasts about as long as the gap between levels, so the
        // bars arrive as the next one does: no pause, no jump.
        let duration = min(0.16, max(0.04, (now - lastShown) * 1.15))
        lastShown = now
        phase += level > 0.02 ? 0.45 : 0
        let heights = VoiceWave.heights(level: level, count: bars.count, phase: phase,
                                        maxHeight: max(VoiceWave.minHeight, bounds.height))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (bar, height) in zip(bars, heights) {
            let from = bar.presentation()?.bounds ?? bar.bounds
            let to = CGRect(x: 0, y: 0, width: VoiceWave.barWidth, height: height)
            bar.bounds = to
            guard !holdsStill, window != nil, from != to else { continue }
            let move = CABasicAnimation(keyPath: "bounds")
            move.fromValue = from
            move.toValue = to
            move.duration = duration
            move.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.add(move, forKey: "level")
        }
        CATransaction.commit()
    }
}
