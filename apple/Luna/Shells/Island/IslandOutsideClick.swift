import CoreGraphics

/// Whether a press off the open island closes it, pure: as Esc does, a click
/// in another app puts the island away (`IslandWindowController`'s global
/// mouse-down monitor, installed only while it is open). Decided on the press
/// alone, so a drag that ends outside never counts.
///
/// Closing answers nothing: `collapse()` only gives the keys back and ends
/// the Inbox's visit (`InboxDeck.ended`); an approval or a question stays in
/// `HookServer`'s queue, in "N need you", the tab's dot and the rung.
enum IslandOutsideClick {
    struct Inputs: Equatable, Sendable {
        var mode: IslandMode
        var view: IslandView
        /// The press is on the island or within its grace (`onIsland`).
        var pressOnIsland: Bool
        var pinned = false
        /// The buddy pulled out of the island, on its way to a window.
        var buddyCarried = false
        /// A window dragged towards the notch (`snapDrags`).
        var snapDragging = false
        /// Ask listening, thinking or moving windows (`askHolds`).
        var askBusy = false
        /// Speak's mic is live: its key is held.
        var speakActive = false
        /// The state machine's greeting: it ends by itself, or as the pointer leaves.
        var greeting = false
        /// An Inbox that opened unasked, the pointer not yet come to it
        /// (`InboxDeck.waitsForPointer`): a click the user was already making
        /// in their app as the card came up is no dismissal.
        var inboxWaitsForPointer = false
        /// A file dragged over the island.
        var fileDragOver = false
        /// A take of Chat's listening: Talk to Chat held, ⌃⌥A in Chat, or
        /// the chat's mic (`AskController.chatTakeListening`).
        var chatTakeListening = false
        /// A polish shown in the notch (`.write`) with its session still up.
        var polishLive = false
    }

    /// The press that closes a polish in the notch ends the polish too, as a
    /// click away ends the floating card's (`WritingService.close`): closing
    /// the island alone left its session and key monitor up, and a later ↩
    /// typed elsewhere in Luna ran Replace on it. Nothing is replaced.
    nonisolated static func endsPolish(_ i: Inputs) -> Bool {
        closes(i) && i.view == .write && i.polishLive
    }

    /// The points of grace around the island, the poll loop's too.
    nonisolated static let grace: CGFloat = 6

    /// Whether `point` (in the panel's space) is on the island or within its
    /// grace: one rect test for the poll loop and the press.
    nonisolated static func onIsland(_ point: CGPoint, island: CGRect) -> Bool {
        island.insetBy(dx: -grace, dy: -grace).contains(point)
    }

    /// The views holding the user's dropped file: its choice, its upload, its email.
    nonisolated static let holdsAFile: Set<IslandView> = [.choose, .uploading, .mail]

    /// Ask's phases a press doesn't end (`AskController.keysLost`'s rule):
    /// the mic held, the model thinking, a plan being applied.
    nonisolated static func askHolds(_ phase: AskFlow.Phase) -> Bool {
        switch phase {
        case .listening, .thinking, .running: true
        case .idle, .asking, .preview, .done, .refused, .failed: false
        }
    }

    /// A window that moved is a drag: every press on a window starts
    /// snapping's tracking, and that alone is not one.
    nonisolated static func snapDrags(_ phase: SnapSession.Phase) -> Bool {
        phase == .armed || phase == .presenting
    }

    nonisolated static func closes(_ i: Inputs) -> Bool {
        guard i.mode == .expanded, !i.pressOnIsland, !i.pinned else { return false }
        if i.buddyCarried || i.snapDragging || i.greeting { return false }
        if i.view == .greeting || holdsAFile.contains(i.view) || i.fileDragOver { return false }
        if i.view == .ask, i.askBusy { return false }
        if i.view == .speak, i.speakActive { return false }
        if IslandTab.of(i.view) == .chat, i.chatTakeListening { return false }
        if i.view == .inbox || i.view == .inboxZero, i.inboxWaitsForPointer { return false }
        return true
    }
}
