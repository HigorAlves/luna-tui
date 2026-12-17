import SwiftUI
import LunaDesign
import AppKit

/// Where the window's traffic lights are, so a button can sit beside them:
/// the right edge of the last one, and their middle's distance from the top.
struct TrafficLightsMetrics: Equatable {
    var trailing: CGFloat
    var centerY: CGFloat
}

/// Measures the traffic lights of the window it is in, and again when the
/// window is resized or enters or leaves full screen (they are gone there:
/// nil). It draws nothing.
struct TrafficLightsReader: NSViewRepresentable {
    let onChange: (TrafficLightsMetrics?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) { view.onChange = onChange }

    final class ReaderView: NSView {
        var onChange: ((TrafficLightsMetrics?) -> Void)?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            // The lights are laid out after the window is shown.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private func report() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let zoom = window.standardWindowButton(.zoomButton), zoom.window != nil else { onChange?(nil); return }
            let frame = zoom.convert(zoom.bounds, to: nil)
            onChange?(TrafficLightsMetrics(trailing: frame.maxX, centerY: window.frame.height - frame.midY))
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// The button that shows and hides the left sidebar, beside the traffic
/// lights. It stays where it is in both states, so the same click that hides
/// the sidebar brings it back; ⌃⌘S does the same from the keyboard.
struct SidebarToggle: View {
    let isShown: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let size = CGSize(width: 28, height: 26)

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.leading").font(.system(size: 14))
                .foregroundStyle(isShown ? Color.secondary : SettingsTheme.accent)
                .frame(width: Self.size.width, height: Self.size.height)
                .background(isShown ? .clear : SettingsTheme.accent.opacity(0.12), in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(Motion.press(reduceMotion), value: isShown)
        .help(isShown ? "Hide the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)")
        .accessibilityLabel(isShown ? "Hide sidebar" : "Show sidebar")
    }

    /// Where its left edge goes: a little right of the traffic lights; in full
    /// screen, with no lights, near the window's edge.
    nonisolated static func leading(lights: TrafficLightsMetrics?) -> CGFloat { (lights?.trailing ?? 8) + 8 }

    /// Where its top edge goes: its middle level with the lights' middle.
    nonisolated static func top(lights: TrafficLightsMetrics?) -> CGFloat { (lights?.centerY ?? 14) - size.height / 2 }

    /// What a band adds to its leading padding while the sidebar is hidden,
    /// so its first piece starts past the lights and this button (a band
    /// already pads 16).
    nonisolated static func bandInset(lights: TrafficLightsMetrics?, sidebarShown: Bool) -> CGFloat {
        sidebarShown ? 0 : max(0, leading(lights: lights) + size.width + 12 - 16)
    }
}

private struct BandLeadingInsetKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    /// Extra leading padding for a `WindowBand`: room for the traffic lights and the sidebar button when the sidebar is hidden.
    var bandLeadingInset: CGFloat {
        get { self[BandLeadingInsetKey.self] }
        set { self[BandLeadingInsetKey.self] = newValue }
    }
}

/// The sidebar button beside the traffic lights, and the room a band leaves
/// for it while the sidebar is hidden. It measures the lights itself.
struct SidebarButton: ViewModifier {
    let isShown: Bool
    let action: () -> Void
    @State private var lights: TrafficLightsMetrics?

    func body(content: Content) -> some View {
        content
            .environment(\.bandLeadingInset, SidebarToggle.bandInset(lights: lights, sidebarShown: isShown))
            .background { TrafficLightsReader { lights = $0 }.frame(width: 0, height: 0) }
            // In the sidebar's top strip, or at the band's start once it is hidden.
            .overlay(alignment: .topLeading) {
                SidebarToggle(isShown: isShown, action: action)
                    .padding(.leading, SidebarToggle.leading(lights: lights))
                    .padding(.top, SidebarToggle.top(lights: lights))
                    .ignoresSafeArea()
            }
    }
}
