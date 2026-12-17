import AVFoundation
import AppKit
import Observation

/// A reply read aloud on the Mac's own voices (Labs: Session tools, the
/// Ghostex study's pin 34): from a reply's ⋯ or ⌘⇧R, or, with Settings →
/// Sessions' Read in the background on (off by default), a reply that lands
/// while Luna is in the background. The synthesizer exists only while it
/// reads; Stop or the end lets it go. Never in the test host.
@MainActor
@Observable
final class ReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ReadAloud()

    /// The reply being read, by message id.
    private(set) var reading: UUID?
    private(set) var spokenSeconds = 0
    private(set) var totalSeconds = 0
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var words = ""
    @ObservationIgnored private var following = false
    @ObservationIgnored private let flags: FeatureFlags

    init(flags: FeatureFlags = .shared) {
        self.flags = flags
        super.init()
    }

    var progress: String { Speakable.progress(spoken: spokenSeconds, of: totalSeconds) }

    func read(_ markdown: String, id: UUID) {
        guard !HookServer.isTestHost else { return }
        stop()
        words = Speakable.text(markdown)
        guard !words.isEmpty else { return }
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        synthesizer = synth
        reading = id
        spokenSeconds = 0
        totalSeconds = max(1, Speakable.seconds(words))
        synth.speak(AVSpeechUtterance(string: words))
    }

    func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
        finished()
    }

    private func finished() {
        synthesizer?.delegate = nil
        synthesizer = nil
        reading = nil
        words = ""
    }

    /// Read in the background: a turn that ends while Luna isn't in front is said, with the setting on.
    func follow(_ store: AgentSessionStore) {
        guard !following, !HookServer.isTestHost else { return }
        following = true
        store.watch(status: { [weak self] session, before in
            guard let self, flags.isOn(.sessionsPro), before == .working, session.status == .idle,
                  Speakable.readsByItself(setting: UserDefaults.standard.bool(forKey: Speakable.backgroundKey), appActive: NSApp.isActive),
                  let reply = ReplyText.lastReply(session.messages, busy: false) else { return }
            self.read(reply.text, id: reply.id)
        }, closed: { _ in })
    }

    // MARK: - The synthesizer's word

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let done = range.location, all = (utterance.speechString as NSString).length, which = ObjectIdentifier(s)
        Task { @MainActor in
            guard let current = self.synthesizer, ObjectIdentifier(current) == which, all > 0 else { return }
            self.spokenSeconds = Int(Double(self.totalSeconds) * Double(done) / Double(all))
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended(ObjectIdentifier(s)) }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended(ObjectIdentifier(s)) }

    private nonisolated func ended(_ which: ObjectIdentifier) {
        Task { @MainActor in
            if let current = self.synthesizer, ObjectIdentifier(current) == which { self.finished() }
        }
    }
}
