import Foundation
import Observation

/// One held take for Ask Luna: the key goes down, the microphone opens, the
/// key comes up and the words go to the flow.
///
/// It has its own `SpeechSession`, so Writing's `SpeakController` keeps its own
/// untouched; `isBusy` says when that one is listening, and the two never open
/// the microphone at once. The microphone is on only between `begin()` and
/// `end()` (or `cancel()`), and a key-up that never comes ends the take at
/// `SpeakController.longest`; a take a click left listening, at
/// `latchedLongest`.
@MainActor
@Observable
final class AskVoice {

    /// A press shorter than this is a tap, not a take.
    nonisolated static let shortest: TimeInterval = 0.4
    /// The longest a take a click left listening runs (`latch()`): with no
    /// key held there is nothing to let go of, so it ends at a minute if
    /// the next click doesn't end it first.
    nonisolated static let latchedLongest: TimeInterval = 60

    private(set) var isListening = false
    /// Why the last take could not start (no microphone, a language the Mac
    /// can't transcribe), for the flow to say.
    private(set) var failure: String?

    /// Words the recognizer settled on, white in the listening view.
    var settled: String { source.settledText }
    /// Words it may still change, grey.
    var volatile: String { source.volatileText }
    /// The microphone's loudness, 0…1, for the wave.
    var level: Float { source.level }

    /// A take the cap ended, with its words (nil for none): the flow carries
    /// on as for a key-up.
    @ObservationIgnored var onEnded: ((String?) -> Void)?

    @ObservationIgnored let source: SpeechSource
    @ObservationIgnored private let isBusy: () -> Bool
    @ObservationIgnored private let sleep: (TimeInterval) async -> Void
    @ObservationIgnored private var starting: Task<Bool, Never>?
    @ObservationIgnored private var cap: Task<Void, Never>?
    /// How long this take may run: five minutes held, a minute latched.
    @ObservationIgnored private var longest = SpeakController.longest

    init(source: SpeechSource = SpeechSession(), isBusy: @escaping () -> Bool,
         sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.source = source
        self.isBusy = isBusy
        self.sleep = sleep
    }

    /// The key went down: listen, unless a take already runs here or in
    /// Writing. True when the microphone is on.
    @discardableResult
    func begin() async -> Bool {
        guard open() else { return false }
        return await opened()
    }

    /// The key went down: the microphone starts opening now, in this turn,
    /// unless a take already runs here or in Writing. True when it is
    /// opening; `opened()` says whether it came on.
    func open() -> Bool {
        failure = nil
        guard !isListening, !isBusy() else { return false }
        isListening = true
        longest = SpeakController.longest
        cap?.cancel()
        cap = nil
        starting = Task { [weak self, source] in
            do {
                try await source.start(locale: Locale.current)
            } catch {
                self?.isListening = false
                self?.failure = error.localizedDescription
                return false
            }
            // Released at once if the take was dropped while the microphone was opening.
            guard let self, self.isListening else { return false }
            self.startCap()
            return true
        }
        return true
    }

    /// Whether the take `open()` started has the microphone on.
    func opened() async -> Bool {
        guard let starting else { return isListening }
        return await starting.value
    }

    /// A click, not a hold, left the take listening (the chat's mic): it
    /// ends at `latchedLongest`, from now if the microphone is already on.
    func latch() {
        guard isListening else { return }
        longest = Self.latchedLongest
        if cap != nil { startCap() }
    }

    private func startCap() {
        cap?.cancel()
        cap = Task { [weak self, sleep, longest] in
            await sleep(longest)
            guard !Task.isCancelled, let self, self.isListening else { return }
            let words = await self.end()
            self.onEnded?(words)
        }
    }

    /// The key came up: the take's words, or nil for a tap or silence. The
    /// microphone is off either way.
    func end() async -> String? {
        _ = await starting?.value
        guard isListening else { return nil }
        cap?.cancel()
        isListening = false
        let take = await source.stop()
        let text = take.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard take.seconds >= Self.shortest, text.contains(where: \.isLetter) else { return nil }
        return text
    }

    /// The take is dropped (esc, the island taken by another view): the
    /// microphone goes off and its words go nowhere.
    func cancel() async {
        _ = await end()
    }

    /// For tests: the cap's sleep and what it ended, finished.
    func waitForCap() async {
        await cap?.value
    }
}
