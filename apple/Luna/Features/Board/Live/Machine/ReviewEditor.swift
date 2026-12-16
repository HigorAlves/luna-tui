import Foundation
import LunaMachine
import Observation

/// The changes a person makes to the review a ticket's gate would post. Held while the page is open, in
/// memory only. The same draft asked again keeps them; a draft that changed drops them, and says so.
@MainActor @Observable
final class ReviewEditor {
    private var held: ReviewEdit?
    /// Said until it is dismissed, when a change was dropped.
    private(set) var note: String?

    /// The edit of this draft: the held one while the draft is the one it started from. Reading changes nothing.
    func current(for draft: ReviewDraft) -> ReviewEdit {
        if let held, held.draft == draft { return held }
        return ReviewEdit(draft)
    }

    /// The gate's draft moved on: what was changed on the old one is dropped.
    func reconcile(_ draft: ReviewDraft) {
        guard let held, held.draft != draft else { return }
        if held.isEdited { note = "The review changed on the machine, so your changes were dropped." }
        self.held = nil
    }

    func change(_ draft: ReviewDraft, _ edit: (inout ReviewEdit) -> Void) {
        reconcile(draft)
        var now = current(for: draft)
        edit(&now)
        held = now.isEdited ? now : nil
    }

    func dismissNote() { note = nil }
}
