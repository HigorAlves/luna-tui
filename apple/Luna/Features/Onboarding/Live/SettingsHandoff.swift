#if !APPSTORE
import AppKit
import SwiftUI
import AVFoundation
import Speech

/// Where the hand-off panel goes, in AppKit's space (y up).
enum HandoffPlacement {
    nonisolated static let margin: CGFloat = 12

    /// Under System Settings' window, centred on it; beside it when there is
    /// no room under it; in the screen's bottom corner when its window isn't
    /// found yet. Always inside `screen`.
    nonisolated static func frame(settings: CGRect?, screen: CGRect, size: CGSize) -> CGRect {
        var origin: CGPoint
        if let settings {
            origin = CGPoint(x: settings.midX - size.width / 2, y: settings.minY - size.height - margin)
            if origin.y < screen.minY + margin {
                origin = CGPoint(x: settings.maxX + margin, y: settings.midY - size.height / 2)
            }
        } else {
            origin = CGPoint(x: screen.maxX - size.width - 24, y: screen.minY + 80)
        }
        origin.x = min(max(origin.x, screen.minX + margin), screen.maxX - size.width - margin)
        origin.y = min(max(origin.y, screen.minY + margin), screen.maxY - size.height - margin)
        return CGRect(origin: origin, size: size)
    }
}

/// What Grant does for each permission, and what is granted now.
@MainActor
struct OnboardingPermissionProbe {
    var granted: () -> Set<OnboardingPermission>
    var request: (OnboardingPermission) -> Void
    /// Puts the hand-off panel away (the permissions step left, the window closed).
    var hide: () -> Void = {}

    static func live(state: IslandState = .shared, calendar: CalendarService = .shared, handoff: SettingsHandoff = .shared) -> OnboardingPermissionProbe {
        OnboardingPermissionProbe(
        granted: {
            var set: Set<OnboardingPermission> = []
            if AccessibilityBridge.isTrusted { set.insert(.accessibility) }
            if state.calendarAccess == .authorized { set.insert(.calendar) }
            if AVAudioApplication.shared.recordPermission == .granted, SFSpeechRecognizer.authorizationStatus() == .authorized {
                set.insert(.microphone)
            }
            return set
        },
        request: { permission in
            switch permission {
            case .accessibility:
                // The system's prompt, then System Settings on the right pane with the helper beside it.
                AccessibilityBridge.requestTrust()
                handoff.show(pane: "Privacy_Accessibility")
            case .calendar:
                calendar.requestAccess()
            case .microphone:
                NSApp.activate()
                Task { @MainActor in
                    let heard = await AVAudioApplication.requestRecordPermission()
                    let speech = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                        SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
                    }
                    // Refused once, the system never asks again: its pane is the only way.
                    if !heard || !speech { handoff.show(pane: "Privacy_Microphone") }
                }
            }
        },
        hide: { handoff.hide() })
    }
}

/// The small panel beside System Settings while the user turns a permission
/// on: Luna's icon to drag into the list, and what to do. It exists only while
/// a pane is open for it; Luna reads System Settings' window by owner and
/// frame, never its title or its contents.
@MainActor
final class SettingsHandoff {
    static let shared = SettingsHandoff()
    static let size = CGSize(width: 250, height: 64)

    private var panel: NSPanel?
    private var finding: Task<Void, Never>?

    /// Opens System Settings on a Privacy pane and shows the helper.
    func show(pane: String) {
        guard !HookServer.isTestHost else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel, settings: nil)
        panel.orderFrontRegardless()
        // System Settings takes a moment to show its window: look a few times, then keep the corner.
        finding?.cancel()
        finding = Task { [weak self] in
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self, let panel = self.panel else { return }
                if let frame = Self.settingsFrame() { self.place(panel, settings: frame); return }
            }
        }
    }

    /// The step moved on, or the window closed.
    func hide() {
        finding?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    private func place(_ panel: NSPanel, settings: CGRect?) {
        let screen = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero
        panel.setFrame(HandoffPlacement.frame(settings: settings, screen: screen, size: Self.size), display: true, animate: false)
    }

    /// System Settings' ordinary window, in AppKit's space; nil when none is listed.
    private static func settingsFrame() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.processIdentifier
        else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let window = list.lazy.compactMap { ListedWindow(info: $0) }.first { $0.pid == pid && $0.layer == 0 && $0.bounds.width > 300 }
        return window.map { DesktopSpace.current.flipped($0.bounds) }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: HandoffCard().lunaEnvironment())
        return panel
    }
}

/// Luna's icon, draggable into the list, and what to do.
private struct HandoffCard: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
                .help("Drag Luna into the list")
            VStack(alignment: .leading, spacing: 1) {
                Text("Turn on Luna").font(.system(size: 13, weight: .semibold))
                Text("Drag me into the list if I'm not there").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: SettingsHandoff.size.width, height: SettingsHandoff.size.height)
        .background(.regularMaterial, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }
}
#endif
