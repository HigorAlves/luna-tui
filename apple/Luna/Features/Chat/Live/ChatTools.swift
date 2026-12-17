import Foundation
import FoundationModels

/// Whether a message points at the window in front: "summarize this page",
/// "what does this say?", "o que diz aqui?". A word check that needs no
/// model, so the window is never read on the model's own initiative.
enum Deixis {

    /// Whole words or runs of words, lowercased with diacritics stripped:
    /// "this" and "here" (and Portuguese's own), as CLAUDE.md has it. Not
    /// "that", as often the chat's last reply, nor "the page" or "the
    /// selection" alone, which could be any.
    static let phrases: [[String]] = [
        "this", "here",
        "isto", "isso", "aqui", "esta pagina", "este codigo",
    ].map { $0.split(separator: " ").map(String.init) }

    nonisolated static func pointsAtWindow(_ message: String) -> Bool {
        let words = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .split { !$0.isLetter }.map(String.init)
        return phrases.contains { phrase in
            words.count >= phrase.count
                && (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
        }
    }

    /// Words that ask about what is selected: "explain this selection",
    /// "fix the selected code". Folded as `phrases` are.
    static let selectionWords: Set<String> = ["selection", "selected", "highlighted", "selecao", "selecionado", "selecionada"]

    /// What of the window a message pointing at it asks for: the selection
    /// alone when it says so, so the rest of the window is never sent for
    /// it; else the whole, which is still the selection when there is one
    /// (`WindowReader`).
    nonisolated static func part(for message: String) -> ReadWindowTool.Part {
        let words = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .split { !$0.isLetter }.map(String.init)
        return words.contains(where: selectionWords.contains) ? .selection : .whole
    }
}

/// readWindow: the window in front's text — its selection, or all of it —
/// only when the user's message points at it, and never twice.
struct ReadWindowTool: Tool {
    let name = "readWindow"
    let description = "Returns the text of the window the user is looking at, its selection or all of it, when they point at it."

    @Generable
    enum Part: String, Sendable { case selection, whole }

    @Generable
    struct Arguments {
        @Guide(description: "selection for the text the user selected, whole for the whole window.")
        var part: Part

        init(part: Part) { self.part = part }
    }

    /// The turn's message points at the window (`Deixis`).
    let pointed: @MainActor @Sendable () -> Bool
    /// The window's text already went with the conversation.
    let attached: @MainActor @Sendable () -> Bool
    let read: @MainActor @Sendable (Part) async -> Result<WindowText, WindowReader.Refusal>

    static let notPointed = "The user hasn't pointed at a window."
    static let alreadyThere = "What the user points at, a window's text or a file, is already in the conversation."

    func call(arguments: Arguments) async throws -> String {
        guard await pointed() else { return Self.notPointed }
        guard await !attached() else { return Self.alreadyThere }
        switch await read(arguments.part) {
        case .failure(let refusal):
            return refusal.note
        case .success(let text):
            // Cut to the smallest context the chat runs on, as a prompt's text is.
            let fitted = await ContextBudget.fit(text.text, tokens: ContextBudget.tokens(forContext: AppleChatEngine.onDeviceTokens),
                                                 count: { ContextBudget.estimate($0) })
            let cut = text.cut || fitted.cut
            return "\(AppleChatEngine.heading(for: text)):\n\(fitted.text)" + (cut ? "\n" + ContextBudget.cutNote : "")
        }
    }

    /// What a read hands back: the chat's context with the text, and how the
    /// read went.
    typealias Capture = @MainActor (PromptTarget, _ selectionOnly: Bool) async
        -> (context: PromptContext?, read: Result<WindowText, WindowReader.Refusal>)

    /// The window "this" reads in the chat as it is: the one its chip names
    /// (`NotchChat.readTarget`).
    @MainActor static func target(in state: IslandState) -> PromptTarget? {
        NotchChat.readTarget(context: state.promptContext, named: state.promptTarget,
                             front: WindowContextCapture.Target(state.lastExternalApp).map { PromptTarget(app: $0) })
    }

    /// The live read of `target`, through the chat's one capture. What it
    /// read goes on the chip, as if Chat had been opened on it — unless the
    /// chat changed while the app answered (a file dropped, the chip's ×,
    /// another window), which is kept. Nothing is read while the chat holds
    /// a file or a window's text: "this" is that.
    @MainActor static func reading(_ part: Part, from target: PromptTarget?, into state: IslandState,
                                   capture: Capture = { await WindowContextCapture.captureReading($0.app, frame: $0.frame, selectionOnly: $1) })
    async -> Result<WindowText, WindowReader.Refusal> {
        guard let target, !NotchChat.holdsContent(state.promptContext) else { return .failure(.nothingToRead) }
        let before = state.promptContext
        let (context, read) = await capture(target, part == .selection)
        if case .success = read, let context, state.promptContext == before {
            state.promptContext = context
            state.promptTarget = target
        }
        return read
    }
}

/// lunaStatus: Luna's own data, a topic at a time (`LunaStatus`).
struct LunaStatusTool: Tool {
    let name = "lunaStatus"
    let description = "Returns what Luna knows of the user's sessions, calendar, focus, pull requests, deploys and desks."

    @Generable
    struct Arguments {
        @Guide(description: "What to tell: one topic, or everything.")
        var topic: LunaStatus.Topic

        init(topic: LunaStatus.Topic) { self.topic = topic }
    }

    let read: @MainActor @Sendable () async -> LunaStatus
    /// The topic told, for the chat: an answer about Luna shows the Inbox's rows.
    var told: @MainActor @Sendable (LunaStatus.Topic) -> Void = { _ in }

    func call(arguments: Arguments) async throws -> String {
        await told(arguments.topic)
        return await read().text(arguments.topic, now: .now)
    }
}
