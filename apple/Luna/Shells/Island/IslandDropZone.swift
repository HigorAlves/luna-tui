import AppKit
import BuddyEngine

/// The drop target over the island: a file dragged from the Finder opens the
/// drop zone and the buddy turns into a mailbox that follows it.
@MainActor
final class IslandDropZone {
    private unowned let host: IslandWindowController
    private var state: IslandState { host.state }
    private var s: IslandServices { host.services }

    init(host: IslandWindowController) { self.host = host }

    /// Where a file dragged from the Finder lands. Over the island the drop
    /// zone opens and the buddy turns into a mailbox that follows the file.
    func target(size: CGSize) -> NSView {
        let target = FileDropNSView(frame: NSRect(origin: .zero, size: size))
        target.autoresizingMask = [.width, .height]
        target.onDragEntered = { [weak self] point in
            Task { @MainActor in
                guard let self else { return }
                let at = self.host.windowToIsland(point)
                self.state.fileDragOver = true
                // The drop sequence goes live before the island switches to
                // it, so its first frame already follows the file.
                self.s.upload.enterZone(x: at.x, y: at.y)
                NotificationCenter.default.post(name: .hookExpand, object: IslandView.upload)
                self.state.buddy.morph(to: 1)
            }
        }
        target.onDragUpdated = { [weak self] point in
            Task { @MainActor in
                guard let self else { return }
                let at = self.host.windowToIsland(point)
                self.s.upload.updateCursor(x: at.x, y: at.y)
            }
        }
        target.onDragExited = {
            Task { @MainActor in
                // The drag goes on elsewhere: the island stays open for it.
                self.state.fileDragOver = false
                self.state.buddy.morph(to: 0)
                self.s.upload.exitZone()
            }
        }
        target.onFilesDropped = { urls in
            Task { @MainActor in await FileDropHandler.handle(urls: urls, state: self.state) }
        }
        return target
    }
}
