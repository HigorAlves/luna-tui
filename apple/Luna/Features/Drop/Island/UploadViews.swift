import SwiftUI
import LunaDesign
import BuddyEngine

/// The file-drop tabs: the drop zone, the bar while a file goes up, and the
/// question of what to do with it once it has.

/// Where a file can be dropped, or picked. The border's march and breath are
/// Core Animation's (`LoopLayer`); the still border under it is what a
/// snapshot shows.
struct UploadView: View {
    var state: IslandState
    @State private var live = false

    private static let green = Color(hex: "#14C37C")
    private var over: Bool { state.fileDragOver }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: LoopLayerView.marchCorner)
                .fill(Color(hex: "#0D1013"))
                .overlay {
                    // A file over the zone lights it from below.
                    RadialGradient(colors: [Self.green.opacity(over ? 0.13 : 0), .clear],
                                   center: .bottom, startRadius: 0, endRadius: 200)
                        .clipShape(.rect(cornerRadius: LoopLayerView.marchCorner))
                }
            border
            HStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 17))
                    .foregroundStyle(Color(hex: "#C7CBD0"))
                    .frame(width: 38, height: 38)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 7) {
                    prompt
                    destinations
                    Text("PDFs, images, code and text. You pick where it goes once it lands.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: "#6E7276"))
                }
            }
            .padding(.leading, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, IslandConst.contentLeading - 10)
    }

    private var border: some View {
        let color = over ? Self.green : .white
        let opacity = over ? LoopLayerView.marchOpacity.over : LoopLayerView.marchOpacity.rest
        return ZStack {
            RoundedRectangle(cornerRadius: LoopLayerView.marchCorner)
                .stroke(color.opacity(Double(opacity)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .opacity(live ? 0 : 1)
            LoopLayer(loop: .march(NSColor(color), breathes: !over), live: $live)
                .opacity(live ? 1 : 0)
        }
    }

    private var prompt: some View {
        HStack(spacing: 4) {
            Text("Drop a file here, or")
            Button("choose one…") { FileDropHandler.choose(state: state) }
                .buttonStyle(.plain)
                .foregroundStyle(Color(hex: state.theme.island))
        }
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(Color(hex: over ? BotState.finished.hex : "#D4D8DD"))
    }

    /// Where the file can go, the first one (what a click on it does) lifted.
    private var destinations: some View {
        let choices = DropChoice.options(session: state.dropTargetSession?.name, buddy: state.buddySettings.buddy)
        return HStack(spacing: 6) {
            ForEach(choices.indices, id: \.self) { index in
                let first = index == 0
                Text(choices[index].label)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: first ? "#F3F7FC" : "#B9BDC4"))
                    .padding(EdgeInsets(top: 3, leading: 9, bottom: 3, trailing: 9))
                    .background(.white.opacity(first ? 0.14 : 0.07), in: .capsule)
            }
        }
    }
}

// MARK: - Uploading

/// The file going up: a bar that fills over `IslandState.uploadDuration`, the
/// name above it, and a tick once `uploadProgress` says it is done.
struct UploadingView: View {
    var state: IslandState

    /// The bar, in the content's coordinates: it runs from x 26 for 526
    /// points at y 58, where the drop moment's progress line is.
    private static let bar = (x: CGFloat(26), y: CGFloat(58), width: CGFloat(526))
    private static let mint = Color(hex: BotState.finished.hex), grey = Color(hex: "#AEB1B6")

    /// How far the bar is after `elapsed` of `duration` seconds: fast at
    /// first, slowing as it nears the end.
    static func progress(elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
        let t = min(1, max(0, elapsed / duration))
        return CGFloat(1 - (1 - t) * (1 - t))
    }

    var body: some View {
        // The clock runs only while a file is going up; the bar reads the
        // time, since `uploadProgress` jumps to 1 only at the end.
        TimelineView(.animation(paused: state.uploadStartTime == nil)) { context in
            let elapsed = state.uploadStartTime.map { context.date.timeIntervalSince($0) } ?? 0
            card(progress: Self.progress(elapsed: elapsed, duration: state.uploadDuration),
                 done: state.uploadProgress >= 0.999)
        }
    }

    private func card(progress: CGFloat, done: Bool) -> some View {
        let filled = Self.bar.width * progress
        let name = state.droppedFile?.name
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 20).fill(Color(hex: "#14161A"))
            // A green glow from below, stronger once the file is up.
            RoundedRectangle(cornerRadius: 20).fill(RadialGradient(
                colors: [Self.mint.opacity(done ? 0.28 : 0.14), .clear],
                center: UnitPoint(x: 0.5, y: 1.4), startRadius: 0, endRadius: 260))
            Group {
                Capsule().fill(.white.opacity(0.09)).frame(width: Self.bar.width, height: 6)
                Capsule().fill(LinearGradient(colors: [Color(hex: "#309564"), Self.mint],
                                              startPoint: .leading, endPoint: .trailing))
                    .frame(width: filled, height: 6)
            }
            .offset(x: Self.bar.x, y: Self.bar.y)
            if progress > 0.01 {
                // The bar's head glows.
                Ellipse().fill(Color(hex: "#88E9B3").opacity(0.45))
                    .frame(width: 28, height: 12).blur(radius: 5)
                    .offset(x: Self.bar.x + filled - 14, y: Self.bar.y - 3)
            }
            HStack(spacing: 0) {
                if done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12))
                    Text("  " + (name ?? "File")).font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Uploading " + (name ?? "file")).font(.system(size: 12.5))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("\(Int(progress * 100)) %").font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                }
            }
            .foregroundStyle(done ? Self.mint : Self.grey)
            .frame(width: Self.bar.width)
            .offset(x: Self.bar.x, y: Self.bar.y - 22)
            // The faint edge every island card has (`CardBackground`).
            RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.035), lineWidth: 1)
        }
    }
}

// MARK: - Choose

/// The file is up: what should happen to it. The first choice is the one a
/// click on the drop zone's first chip promised, so it is the primary button.
struct ChooseView: View {
    var state: IslandState

    var body: some View {
        let choices = DropChoice.options(session: state.dropTargetSession?.name, buddy: state.buddySettings.buddy)
        VStack(alignment: .leading, spacing: 8) {
            Text("\(state.droppedFile?.name ?? "file") is ready.").font(.system(size: 14, weight: .semibold))
            Text("What should happen to it?").font(.system(size: 12.5)).foregroundStyle(Color(hex: "#9398A1"))
            HStack(spacing: 8) {
                ForEach(choices.indices, id: \.self) { index in
                    let choice = choices[index]
                    let act = { FileDropHandler.perform(choice, state: state) }
                    if index == 0 { PrimaryButton(choice.label, action: act) } else { SecondaryButton(choice.label, action: act) }
                }
            }
        }
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { CardBackground(wash: .green) }
        .padding(.leading, IslandConst.contentLeading - 10)
    }
}

// MARK: - Mail
