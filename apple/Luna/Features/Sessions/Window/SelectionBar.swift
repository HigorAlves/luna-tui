import SwiftUI
import AppKit

/// The frosted bar over words picked in the thread (Labs: Session tools), as the thread study
/// draws it: Copy · Add to chat · Reply.
///
/// SwiftUI's selectable text says nothing of what is selected, so the bar is offered where a
/// drag or a double click let go in the thread, and its buttons read the selection the one way
/// AppKit offers: the responder's own Copy, the pasteboard put back as it was right after.
struct SelectionBar: View {
    let onCopy: () -> Void
    let onAdd: () -> Void
    let onReply: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            item("Copy", "doc.on.doc", onCopy)
            item("Add to chat", "text.append", onAdd)
            item("Reply", "arrowshape.turn.up.left", onReply)
        }
        .padding(4)
        .background(.regularMaterial, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.16), radius: 14, y: 8)
        .fixedSize()
    }

    private func item(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12))
                .padding(.horizontal, 9).frame(height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Where a drag or a double click let go in the thread, heard while the thread shows: a local
/// mouse monitor that exists only then, and does nothing but note the point.
@MainActor
final class SelectionWatch {
    private var monitor: Any?
    private var down: NSPoint?

    /// `onRelease` gets where words were picked, in the window's top-left coordinates, or nil
    /// for a plain click (heard before the click lands, so a button under it still gets it).
    func start(onRelease: @escaping (CGPoint?) -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, let window = event.window, window == NSApp.keyWindow else { return event }
            if event.type == .leftMouseDown {
                self.down = event.locationInWindow
            } else if let down = self.down {
                let p = event.locationInWindow
                if SelectionWatch.picked(from: down, to: p, clicks: event.clickCount), let content = window.contentView {
                    onRelease(CGPoint(x: p.x, y: content.bounds.height - p.y))
                } else {
                    onRelease(nil)
                }
                self.down = nil
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// A drag of a few points or a double (or triple) click picks words; a plain click doesn't.
    nonisolated static func picked(from: CGPoint, to: CGPoint, clicks: Int) -> Bool {
        clicks >= 2 || hypot(to.x - from.x, to.y - from.y) > 4
    }

    /// What is selected now, read through the responder's Copy; the pasteboard is put back.
    static func selectedText() -> String? {
        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { item in
            item.types.reduce(into: [NSPasteboard.PasteboardType: Data]()) { $0[$1] = item.data(forType: $1) }
        }
        let before = board.changeCount
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        guard board.changeCount != before else { return nil }
        let text = board.string(forType: .string)
        board.clearContents()
        board.writeObjects(saved.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        })
        return text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? text : nil
    }
}
