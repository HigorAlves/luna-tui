import Foundation

/// The session composer's microphone (docs/notch/SESSION-ROADMAP.md §4.14): a take
/// of its own on Apple's on-device recognizer, opened by a click and closed by
/// the next (a minute at most, `AskVoice.latchedLongest`), never while
/// Writing's or Ask Luna's take listens. Nothing is recorded; the words go
/// into the field and are sent only by the user's ↩.
@MainActor
enum ComposerVoice {
    static let shared = AskVoice(isBusy: { SpeakController.shared.isListening || AskController.shared.voice.isListening })

    /// The draft with what was said after it, a space between.
    nonisolated static func appending(_ words: String, to draft: String) -> String {
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return draft }
        if draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") { return draft + said }
        return draft + " " + said
    }
}
