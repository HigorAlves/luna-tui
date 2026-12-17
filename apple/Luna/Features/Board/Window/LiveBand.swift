import SwiftUI
import AppKit
import BuddyEngine
import LunaDesign

/// The thin gradient band that circles a card's border while its agent
/// works. Core Animation turns it (`LoopLayer.orbit`), so a board full of
/// working cards costs the app no frames; until the layer is in a window
/// (a snapshot) the same band is drawn still.
struct LiveBand: View {
    let corner: CGFloat
    var width: CGFloat = 1.5
    @State private var live = false

    /// Working blue into thinking lavender: the island's own colours.
    nonisolated static var colors: (from: String, to: String) { (BotState.working.hex, BotState.thinking.hex) }

    var body: some View {
        let from = Color(hex: Self.colors.from), to = Color(hex: Self.colors.to)
        ZStack {
            LoopLayer(loop: .orbit(NSColor(from), NSColor(to), corner: corner, width: width), live: $live)
            if !live {
                RoundedRectangle(cornerRadius: corner)
                    .strokeBorder(AngularGradient(colors: [from, to, from.opacity(0.25), from], center: .center), lineWidth: width)
            }
        }
        .allowsHitTesting(false)
    }
}
