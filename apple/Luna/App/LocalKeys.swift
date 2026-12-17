import AppKit
import SwiftUI

extension View {
    /// Keys pressed while this view shows in one of Luna's windows; return
    /// true to take the key. The monitor exists only while the view does.
    func localKeys(_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool) -> some View {
        modifier(LocalKeys(handle: handle))
    }
}

private struct LocalKeys: ViewModifier {
    let handle: @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [handle] event in
                    let code = event.keyCode, modifiers = event.modifierFlags
                    let taken = MainActor.assumeIsolated { handle(code, modifiers) }
                    return taken ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}
