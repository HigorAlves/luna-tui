import AppKit
import SwiftUI
import BuddyEngine

// MARK: - The drop target

/// Where files dragged from the Finder land on the island. Laid over the
/// island by `IslandWindowController` but invisible to clicks: AppKit hands a
/// drag to a registered view whatever its hitTest says, and SwiftUI's own
/// hit-testing is left alone.
final class FileDropNSView: NSView {
    var onDragEntered: ((CGPoint) -> Void)?
    var onDragUpdated: ((CGPoint) -> Void)?
    var onDragExited: (() -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ drag: NSDraggingInfo) -> NSDragOperation {
        onDragEntered?(drag.draggingLocation)
        return .copy
    }

    override func draggingUpdated(_ drag: NSDraggingInfo) -> NSDragOperation {
        onDragUpdated?(drag.draggingLocation)
        return .copy
    }

    override func draggingExited(_ drag: NSDraggingInfo?) {
        onDragExited?()
    }

    /// Takes file URLs only; anything else is refused.
    override func performDragOperation(_ drag: NSDraggingInfo) -> Bool {
        let files = drag.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                        options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !files.isEmpty else { return false }
        onFilesDropped?(files)
        return true
    }
}

// MARK: - What a drop does

enum FileDropHandler {
    /// Hands the dropped file to a Claude Code session: the session opens with
    /// the file attached to its composer, waiting for what to do with it.
    @MainActor
    static func sendToSession(state: IslandState) {
        guard let file = state.droppedFile?.url, let session = state.dropTargetSession else { return }
        state.sessionAttachment = file
        // The session the choice named, and no other: a session opened earlier
        // must not get the file (`openSessionId` outranks the focus).
        state.setFocus(session.id)
        state.openSessionId = session.id
        state.setView(.session)
    }

    /// Does what the user chose for the dropped file.
    ///
    /// It only says where to go. The island fades the canvas out and stops
    /// the upload engine when it has faded (`IslandContainer.follow`). The
    /// fade and a timer to stop the engine used to start here, while the
    /// island stopped the engine the moment the view changed: the canvas
    /// faded out from its first frame.
    @MainActor
    static func perform(_ choice: DropChoice, state: IslandState) {
        // The file is for the chat only when asked about; sent elsewhere, it
        // must not ride along with a later chat message.
        if case .ask = choice {} else if case .file = state.promptContext { state.promptContext = nil }
        switch choice {
        case .sendTo: sendToSession(state: state)
        case .ask: state.setView(.prompt)
        case .email: state.setView(.mail)
        }
    }

    /// Picks a file without dragging, then plays the same drop.
    @MainActor
    static func choose(state: IslandState, sounds: SoundEngine = .shared, uploads: UploadSequenceEngine = .shared) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Drop"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The island may have closed under the panel: bring it back for the drop.
        uploads.enterZone(x: 320, y: 88)
        NotificationCenter.default.post(name: .hookExpand, object: IslandView.upload)
        Task { await handle(urls: [url], state: state, sounds: sounds, uploads: uploads) }
    }

    /// Plays the drop for the first file: the buddy takes it at once while
    /// a copy is made in Luna's inbox behind it, the bar fills with a tick
    /// every tenth, and the choices come up once the buddy is done.
    @MainActor
    static func handle(urls: [URL], state: IslandState, sounds: SoundEngine = .shared, uploads: UploadSequenceEngine = .shared) async {
        guard let original = urls.first else { return }
        let name = original.lastPathComponent
        let upload = 2.4
        // The original stands in until its copy lands: nothing waits on the disk.
        show(DroppedFile(url: original, name: name), in: state)
        state.uploadProgress = 0
        state.fileDragOver = false
        uploads.performDrop(uploadDuration: upload)
        Task.detached {
            guard let copy = copyToInbox(original, named: name) else { return }
            await show(DroppedFile(url: copy, name: name), in: state)
        }

        state.buddy.gulp()
        sounds.play("approve")
        state.buddy.emote(.happy)
        state.buddy.morph(to: 0)
        state.uploadDuration = upload
        state.uploadStartTime = Date()
        // The canvas carries on: `.uploading` is part of the drop's flow.
        state.setView(.uploading)

        // The glide back and the buddy's own take come before the bar (`DropScene`).
        let lead = DropScene.progressStarts - DropScene.drop
        Task { await tickAlong(after: lead, over: upload, sounds: sounds) }
        try? await Task.sleep(for: .seconds(lead + upload))
        // The bar is full, and shows its tick.
        sounds.play("approve")
        state.buddy.emote(.happy)
        // The buddy's success, and its move over to the choices.
        try? await Task.sleep(for: .seconds(1.25))
        state.uploadProgress = 0
        state.uploadStartTime = nil
        // The canvas draws the choices; the island stops its engine once they are left.
        state.setView(.choose)
    }

    @MainActor
    private static func show(_ file: DroppedFile, in state: IslandState) {
        state.droppedFile = file
        state.promptContext = .file(name: file.name, fileURL: file.url)
    }

    /// A copy of `file` in Luna's inbox, replacing any of the same name; nil
    /// when it cannot be made, and the original is used.
    nonisolated private static func copyToInbox(_ file: URL, named name: String) -> URL? {
        let inbox = HookServer.supportDir.appending(path: "inbox")
        let copy = inbox.appending(path: name)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: copy)
        return (try? FileManager.default.copyItem(at: file, to: copy)) != nil ? copy : nil
    }

    /// A tick for each tenth of the bar, the bar starting `lead` from now.
    @MainActor
    private static func tickAlong(after lead: Double, over upload: Double, sounds: SoundEngine) async {
        let start = Date().addingTimeInterval(lead)
        var tenths = 0
        while tenths < 9 {
            try? await Task.sleep(for: .milliseconds(80))
            let reached = Int(min(1, max(0, Date().timeIntervalSince(start) / upload)) * 10)
            if reached > tenths {
                sounds.play("tick")
                tenths = reached
            }
        }
    }
}
