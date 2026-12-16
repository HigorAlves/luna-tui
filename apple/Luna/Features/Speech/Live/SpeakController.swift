import AppKit
import Observation

/// A take, from the talk key's press to its release. Dictate: what was said,
/// cleaned of fillers and repeats, tidied by the model only when it kept the
/// words, ready to insert where the caret was. Practice: how it was said —
/// pace, fillers, pauses — and a stronger version to say again.
@MainActor
@Observable
final class SpeakController {
    static let shared = SpeakController(source: SpeechSession(), model: WritingService.shared.model)

    enum Mode: Equatable { case dictate, practice }

    struct Dictation: Equatable {
        var heard: String
        var text: String
        var fillers: Int
        var repeats: Int
        var appName: String?
    }

    struct Practice: Equatable {
        var heard: String
        var metrics: SpeechMetrics
        var better: String
        var tip: String
        /// Read-aloud mode: the passage's words not heard, by index.
        var missed: [Int]?
        var passage: String?
    }

    enum Phase: Equatable {
        case idle, listening, processing
        case dictated(Dictation)
        case practiced(Practice)
        case failed(String)
    }

    var phase: Phase = .idle
    private(set) var mode: Mode = .dictate
    /// Practice reads this passage aloud instead of speaking freely.
    var readAloud: String?
    /// Earlier takes' paces, to see them move on "Say it again".
    private(set) var history: [Int] = []

    @ObservationIgnored let source: SpeechSource
    @ObservationIgnored private let model: WritingModel
    @ObservationIgnored private let context: () -> WritingContext?
    @ObservationIgnored var coach: WritingCoach?
    /// The app in front when the take began: where dictation goes.
    @ObservationIgnored private(set) var target: NSRunningApplication?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var startError: Error?
    /// A take cut short (Practice chosen mid-take, the notch closed): the microphone going off.
    @ObservationIgnored private var cancelling: Task<Void, Never>?
    /// The end of a take whose key-up never came.
    @ObservationIgnored private var cap: Task<Void, Never>?
    /// Whether Ask Luna's take has the microphone (`AskVoice.isListening`).
    @ObservationIgnored var isBusy: @MainActor () -> Bool

    /// No take is longer than five minutes: a lost key-up never leaves the microphone on.
    static let longest: TimeInterval = 300

    init(source: SpeechSource, model: WritingModel,
         writing: WritingService = .shared,
         context: (() -> WritingContext?)? = nil,
         isBusy: (@MainActor () -> Bool)? = nil) {
        self.source = source
        self.model = model
        self.context = context ?? { writing.context(for: "") }
        // Ask Luna's take has the microphone: `AskController.live` says so once it is built.
        self.isBusy = isBusy ?? { false }
    }

    var isActive: Bool { phase != .idle }

    /// This take has the microphone: Ask Luna's take waits for it to let go.
    /// A result on show does not hold it.
    var isListening: Bool { phase == .listening }

    /// Ask Luna's take has the microphone: the two never open it at once.
    var microphoneIsBusy: Bool { isBusy() }

    // MARK: - A take

    /// The key went down. Nothing while a take runs here, or Ask Luna's has
    /// the microphone.
    func begin(mode: Mode) async {
        guard phase != .listening, phase != .processing, !isBusy() else { return }
        self.mode = mode
        let front = NSWorkspace.shared.frontmostApplication
        target = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front
        phase = .listening
        startError = nil
        let task = Task { [source] in
            do { try await source.start(locale: Locale.current) } catch { self.startError = error }
        }
        starting = task
        await task.value
        if let startError {
            phase = .failed(startError.localizedDescription)
            return
        }
        cap?.cancel()
        cap = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.longest))
            guard !Task.isCancelled else { return }
            await self?.finish()
        }
    }

    /// The key came up.
    func finish() async {
        await starting?.value
        guard phase == .listening else { return }
        cap?.cancel()
        phase = .processing
        let take = await source.stop()
        guard !take.text.isEmpty else {
            phase = .idle
            return
        }
        coach?.recordTalk(seconds: take.seconds)
        let context = context()
        let language = context?.language.flatMap { $0.hasPrefix("pt") ? "pt" : nil } ?? "en"
        switch mode {
        case .dictate:
            let cleaned = FillerCleaner.clean(take.text, language: language)
            var text = cleaned.text
            if let context, let tidied = try? await model.tidy(cleaned.text, context: context),
               TidyGuard.accepts(cleaned: cleaned.text, tidied: tidied) {
                text = tidied
            }
            phase = .dictated(Dictation(heard: take.text, text: text, fillers: cleaned.fillers, repeats: cleaned.repeats,
                                        appName: target?.localizedName))
        case .practice:
            let metrics = SpeechMetrics.measure(take.words, language: language)
            history.append(metrics.wordsPerMinute)
            var better = "", tip = ""
            if let context, let coaching = try? await model.coach(take.text, context: context) {
                (better, tip) = coaching
            }
            let missed = readAloud.map { ReadAloudCheck.missed(target: $0, heard: take.text) }
            phase = .practiced(Practice(heard: take.text, metrics: metrics, better: better, tip: tip,
                                        missed: missed, passage: readAloud))
        }
    }

    // MARK: - After

    /// The dictation, in the app it was spoken for. True when it landed.
    func insert(using insert: (String, NSRunningApplication?) async -> Bool) async -> Bool {
        guard case .dictated(let d) = phase else { return false }
        let done = await insert(d.text, target)
        close()
        return done
    }

    func makeFormal() async {
        guard case .dictated(var d) = phase, let context = context() else { return }
        if let formal = try? await model.rewrite(d.text, tone: .professional, target: nil, context: context),
           FactGuard.addedFacts(original: d.text, rewrite: formal).isEmpty {
            d.text = formal
            phase = .dictated(d)
        }
    }

    /// Ends a take without using it: the microphone goes off.
    func cancelTake() async {
        stopListening()
        await cancelling?.value
    }

    /// For tests: a cut-short take's microphone, off.
    func waitForCancel() async {
        await cancelling?.value
    }

    /// The source stopped when a take is under way; the phase back to idle.
    private func stopListening() {
        cap?.cancel()
        guard phase == .listening else { return }
        phase = .idle
        let started = starting
        cancelling = Task { [source] in
            await started?.value
            _ = await source.stop()
        }
    }

    /// Practice again; reading the stronger version aloud when asked.
    func again(readingAloud: Bool) {
        stopListening()
        if readingAloud, case .practiced(let p) = phase, !p.better.isEmpty { readAloud = p.better }
        mode = .practice
        phase = .idle
    }

    func startPractice() {
        stopListening()
        readAloud = nil
        history = []
        mode = .practice
        phase = .idle
    }

    func close() {
        stopListening()
        phase = .idle
        readAloud = nil
        history = []
        target = nil
    }

    var resultText: String? {
        switch phase {
        case .dictated(let d): d.text
        case .practiced(let p): p.better.isEmpty ? nil : p.better
        default: nil
        }
    }
}
