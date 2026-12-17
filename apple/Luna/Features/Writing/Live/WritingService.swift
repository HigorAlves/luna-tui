import AppKit
import NaturalLanguage
import Observation

/// Where a polish puts its result: back into the app, or on the clipboard.
@MainActor
protocol TextBridge {
    /// Replaces the selection the text came from; false when it moved or can't be reached.
    func replace(with text: String, expecting original: String, in source: SourcedText) async -> Bool
    /// Pastes at the caret of the app in front; false when it couldn't (the text is copied then).
    func paste(_ text: String) async -> Bool
    func copy(_ text: String)
}

enum ReplaceOutcome: Equatable, Sendable {
    case replaced
    case copied
    /// The selection moved while the card was open: copied instead.
    case stale
}

/// Runs a polish: the system checker's fixes at once, Apple's model's a
/// moment later, merged, every one on until the user drops it. Writing never
/// goes to Claude, and nothing is put back without the user's key or click.
@MainActor
@Observable
final class WritingService {
    static let shared = WritingService()

    var session: PolishSession?

    @ObservationIgnored let model: WritingModel
    @ObservationIgnored private let bridge: TextBridge
    @ObservationIgnored private let system: AssistantSystem
    @ObservationIgnored private let settings: () -> WritingSettings
    @ObservationIgnored private let preference: () -> AssistantPreference
    @ObservationIgnored private let privateCloudOn: () -> Bool
    @ObservationIgnored var coach: WritingCoach?
    /// Called as a session ends, so the card or the notch can go.
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The rewrite on its way, if one is.
    @ObservationIgnored var rewriteTask: Task<Void, Never>?

    init(model: WritingModel = AppleWritingModel(), bridge: TextBridge = LiveTextBridge(),
         system: AssistantSystem = LiveAssistantSystem(),
         state: IslandState = .shared,
         settings: (() -> WritingSettings)? = nil,
         preference: (() -> AssistantPreference)? = nil,
         privateCloudOn: (() -> Bool)? = nil) {
        self.model = model
        self.bridge = bridge
        self.system = system
        self.settings = settings ?? { state.writing }
        self.preference = preference ?? { state.assistantEngine }
        self.privateCloudOn = privateCloudOn ?? { state.usePrivateCloud }
    }

    // MARK: - A polish

    func polish(_ source: SourcedText) {
        task?.cancel()
        let s = settings()
        let language = Self.language(of: source.text)
        session = PolishSession(source: source,
                                fixes: SpellLayer.check(source.text, language: language ?? "en", dictionary: s.dictionary),
                                defaultTone: ToneDefaults.tone(forApp: source.bundleId, overrides: s.toneByApp))
        task = Task { [weak self] in await self?.askModel(source.text, language: language) }
    }

    /// For tests and Shortcuts: the model's part of the polish, finished.
    func waitForModel() async {
        await task?.value
    }

    /// The fixes of `text`, applied, with no card: Shortcuts' and Spotlight's "Polish Text".
    func autoFix(_ text: String) async -> String {
        let scratch = self.scratch()
        scratch.polish(SourcedText(text: text, origin: .service))
        await scratch.waitForModel()
        return scratch.session?.fixedText ?? text
    }

    /// A service of its own for Shortcuts, so a run never touches the card open on screen.
    func scratch() -> WritingService {
        WritingService(model: model, bridge: bridge, system: system, settings: settings, preference: preference,
                       privateCloudOn: privateCloudOn)
    }

    private func askModel(_ text: String, language: String?) async {
        let s = settings()
        let fits = (text as NSString).length <= Self.chunkBudget(contextTokens: system.onDeviceTokens)
        let pref = [.claude, .codex].contains(preference()) ? AssistantPreference.auto : preference()
        let route = AssistantRouter.route(preference: pref, apple: system.apple, privateCloud: system.privateCloud,
                                          privateCloudOn: privateCloudOn(), ready: [], fitsOnDevice: fits)
        guard case .engine(let engine, _) = route else {
            if case .unavailable(.apple(let reason)) = route { finish(status: .modelUnavailable(Self.message(for: reason))) }
            else { finish(status: .modelUnavailable(Self.message(for: .appleIntelligenceNotEnabled))) }
            return
        }
        var context = WritingContext(language: language, englishVariant: s.englishVariant, engine: engine)
        do {
            let (fixes, tone) = try await corrections(text, context: context)
            merge(fixes, tone: tone, engine: engine)
        } catch where engine == .privateCloud && Self.isPrivateCloudFailure(error) {
            // Private Cloud gave out: the Mac reads it, a piece at a time.
            context.engine = .onDevice
            do {
                let (fixes, tone) = try await corrections(text, context: context)
                merge(fixes, tone: tone, engine: .onDevice)
            } catch {
                return fail(error)
            }
        } catch {
            return fail(error)
        }
        await explain(text, context: context)
    }

    /// The model's corrections of `text` as fixes, in one call or a piece at a
    /// time on the Mac. A piece the model rewrote instead of correcting gives none.
    private func corrections(_ text: String, context: WritingContext) async throws -> ([Fix], [String]) {
        let budget = Self.chunkBudget(contextTokens: system.onDeviceTokens)
        let chunks = context.engine == .onDevice ? Chunker.chunks(text, budget: budget) : [Chunk(text: text, offset: 0)]
        var fixes: [Fix] = []
        var tone: [String] = []
        for chunk in chunks {
            try Task.checkCancellation()
            let piece = chunk.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            let reply = try await model.correct(chunk.text, context: context)
            if tone.isEmpty { tone = reply.tone }
            // The model drops a chunk's trailing blank lines: they are not a change.
            let corrected = Self.keepingTrailingSpace(of: chunk.text, in: reply.corrected)
            guard !WordDiff.isRewrite(original: chunk.text, corrected: corrected) else { continue }
            fixes += WordDiff.fixes(original: chunk.text, corrected: corrected).map { fix in
                var shifted = fix
                shifted.range.location += chunk.offset
                return shifted
            }
        }
        return (fixes, tone)
    }

    private func merge(_ modelFixes: [Fix], tone: [String], engine: AssistantEngine) {
        guard !Task.isCancelled, var s = session else { return }
        let dictionary = Set(settings().dictionary.map { $0.lowercased() })
        let kept = modelFixes.filter { !dictionary.contains($0.original.lowercased()) }
        s.fixes = SpanLocator.merge(checker: s.fixes, model: kept)
        s.tone = tone
        s.engine = engine
        s.status = .ready
        s.explaining = s.fixes.contains { $0.why.isEmpty }
        session = s
    }

    /// The reasons, from a second call: the fixes are already on the card.
    private func explain(_ text: String, context: WritingContext) async {
        guard let s = session, s.explaining else { return }
        let waiting = s.fixes.filter { $0.why.isEmpty }
        let explained = try? await model.explain(waiting.map { ($0.original, $0.replacement) }, in: text, context: context)
        guard !Task.isCancelled else { return }
        update { s in
            for (index, fix) in waiting.enumerated() {
                guard let i = s.fixes.firstIndex(where: { $0.id == fix.id }) else { continue }
                if let e = explained?[index] {
                    s.fixes[i].why = e.why
                    if !e.rule.isEmpty { s.fixes[i].rule = e.rule }
                    // A fix's look-alike kind stands; the model names the others.
                    if ![.capitalization, .punctuation].contains(s.fixes[i].kind) { s.fixes[i].kind = e.kind }
                }
                if s.fixes[i].rule.isEmpty { s.fixes[i].rule = s.fixes[i].kind.rawValue }
            }
            s.explaining = false
        }
    }

    nonisolated static func keepingTrailingSpace(of original: String, in corrected: String) -> String {
        let trailing = original.reversed().prefix { $0.isWhitespace || $0.isNewline }
        let trimmed = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = original.prefix { $0.isWhitespace || $0.isNewline }
        return String(leading) + trimmed + String(trailing.reversed())
    }

    private func fail(_ error: Error) {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        let line: String = switch error as? ChatEngineError {
        case .refused: "Apple's model declined this text: spelling only."
        case .privateCloudQuota, .privateCloudUnavailable: "Apple's Private Cloud can't be reached: spelling only."
        case .noModelInTests: "No model in tests: spelling only."
        default: "Apple's model couldn't read this: spelling only."
        }
        finish(status: .modelUnavailable(line))
    }

    private func finish(status: PolishSession.Status) {
        guard var s = session else { return }
        s.status = status
        session = s
    }

    // MARK: - The keys

    func move(_ delta: Int) { session?.move(delta) }
    func toggleFocused() { session?.toggleFocused() }
    func toggle(_ id: Fix.ID) { session?.toggle(id) }

    // MARK: - Putting it back

    /// Puts the result back where the text came from: into the selection, or
    /// onto the clipboard. The card goes first, so a paste lands in the app.
    @discardableResult
    func replace() async -> ReplaceOutcome {
        guard let s = session else { return .copied }
        let text = s.resultText
        record(s)
        close()
        switch s.source.origin {
        case .selection, .copiedSelection:
            if await bridge.replace(with: text, expecting: s.source.text, in: s.source) { return .replaced }
            bridge.copy(text)
            return .stale
        case .clipboard, .service:
            bridge.copy(text)
            return .copied
        }
    }

    /// Pastes the result where the caret is (⌘⏎), in the app in front. False when it was copied instead.
    @discardableResult
    func pasteHere() async -> Bool {
        guard let s = session else { return false }
        record(s)
        close()
        return await bridge.paste(s.resultText)
    }

    func copyResult() {
        guard let s = session else { return }
        record(s)
        close()
        bridge.copy(s.resultText)
    }

    /// Ends the session: the text is forgotten.
    func close() {
        task?.cancel()
        task = nil
        rewriteTask?.cancel()
        rewriteTask = nil
        guard session != nil else { return }
        session = nil
        onClose?()
    }

    private func record(_ s: PolishSession) {
        if case .rewrite = s.mode, s.rewrites.indices.contains(s.rewriteIndex) { coach?.recordRewrite() }
        else { coach?.recordTaken(s.fixes.filter(\.isOn), text: s.source.text) }
    }

    // MARK: - Session edits for Rewrite (see the extension)

    func update(_ edit: (inout PolishSession) -> Void) {
        guard var s = session else { return }
        edit(&s)
        session = s
    }

    var currentSettings: WritingSettings { settings() }
    func context(for text: String) -> WritingContext? {
        let fits = (text as NSString).length <= Self.chunkBudget(contextTokens: system.onDeviceTokens)
        let pref = [.claude, .codex].contains(preference()) ? AssistantPreference.auto : preference()
        guard case .engine(let engine, _) = AssistantRouter.route(preference: pref, apple: system.apple,
                                                                   privateCloud: system.privateCloud,
                                                                   privateCloudOn: privateCloudOn(), ready: [],
                                                                   fitsOnDevice: fits) else { return nil }
        return WritingContext(language: Self.language(of: text), englishVariant: settings().englishVariant, engine: engine)
    }

    // MARK: - What it decides

    /// Characters of text per on-device call: about a third of the context,
    /// leaving room for the instructions, the schema and a reply that quotes it.
    nonisolated static func chunkBudget(contextTokens: Int) -> Int { contextTokens }

    /// Private Cloud's quota spent or the service out of reach: the Mac takes over.
    nonisolated static func isPrivateCloudFailure(_ error: Error) -> Bool {
        switch error as? ChatEngineError {
        case .privateCloudQuota, .privateCloudUnavailable: true
        default: false
        }
    }

    nonisolated static func language(of text: String) -> String? {
        NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
    }

    nonisolated static func message(for reason: AppleUnavailable) -> String {
        switch reason {
        case .appleIntelligenceNotEnabled: "Apple Intelligence is off: spelling only."
        case .deviceNotEligible: "This Mac can't run Apple Intelligence: spelling only."
        case .modelNotReady: "Apple Intelligence is still getting ready: spelling only."
        }
    }
}

/// The app's way back: Accessibility in the direct build, the clipboard in both.
@MainActor
struct LiveTextBridge: TextBridge {
    private let state: IslandState

    init(state: IslandState = .shared) { self.state = state }

    func replace(with text: String, expecting original: String, in source: SourcedText) async -> Bool {
        #if APPSTORE
        return false
        #else
        guard let pid = source.processId, let app = NSRunningApplication(processIdentifier: pid) else { return false }
        switch source.origin {
        case .selection:
            guard let element = SelectionBridge.focusedElement(of: app) else { return false }
            return SelectionBridge.replaceSelection(element, with: text, expecting: original)
        case .copiedSelection:
            // Accessibility couldn't read it: copied again and compared, so a
            // selection that moved while the card was open is never pasted over.
            guard await SelectionBridge.focus(app),
                  await SelectionBridge.copySelection(neverRead: state.writing.neverRead) == original
            else { return false }
            return await SelectionBridge.paste(text, into: app)
        case .clipboard, .service:
            return false
        }
        #endif
    }

    func paste(_ text: String) async -> Bool {
        #if APPSTORE
        copy(text)
        return false
        #else
        if await SelectionBridge.paste(text) { return true }
        copy(text)
        return false
        #endif
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
