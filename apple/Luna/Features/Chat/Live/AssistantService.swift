import Foundation
import LunaCore
import FoundationModels
import BuddyEngine

/// What the router needs to know of the system, asked as a message goes.
@MainActor
protocol AssistantSystem {
    var apple: AppleAvailability { get }
    var privateCloud: PrivateCloudState { get }
    /// Who off the Mac can answer now: a key in the Keychain, or a CLI
    /// signed in, by the access the user chose.
    var ready: Set<AssistantProvider> { get }
    /// The on-device model's context, in tokens.
    var onDeviceTokens: Int { get }
}

/// The system as it is. Reading availability runs no model.
struct LiveAssistantSystem: AssistantSystem {
    private let state: IslandState
    private let keychain: KeychainStore
    private let signIn: AssistantSignIn

    init(state: IslandState = .shared, keychain: KeychainStore = .shared, signIn: AssistantSignIn = .shared) {
        self.state = state
        self.keychain = keychain
        self.signIn = signIn
    }

    var apple: AppleAvailability { AppleAvailability(SystemLanguageModel.default.availability) }

    var privateCloud: PrivateCloudState {
        guard #available(macOS 27, *) else { return .unsupported }
        let model = PrivateCloudComputeLanguageModel()
        guard model.availability == .available else { return .unavailable }
        let quota = model.quotaUsage
        return .available(quotaReached: quota.isLimitReached, resetDate: quota.resetDate)
    }

    var ready: Set<AssistantProvider> {
        AssistantSignIn.ready(accounts: state.assistantAccounts,
                              hasKey: { [keychain] in !(keychain.get($0.keyItem) ?? "").isEmpty },
                              signedIn: signIn.signedIn)
    }

    /// The model's context never changes while Luna runs, and asking costs about 14 ms
    /// (measured): the route is worked out on every redraw of the chat, and the Chat
    /// tab opening paid it several times over. Asked once, off the main thread when
    /// `warm()` runs at launch.
    nonisolated private static let contextTokens = SystemLanguageModel.default.contextSize
    var onDeviceTokens: Int { Self.contextTokens }

    /// Reads the context size now, away from the main thread, so the first redraw of the chat doesn't.
    nonisolated static func warm() {
        Task.detached(priority: .utility) { _ = contextTokens }
    }
}

/// The notch's chat: routes each message to an engine, streams the reply
/// into `IslandState.chatHistory` once a beat, names the engine on it, and has
/// the buddy emote its mood. Claude and Codex answer only when the router or
/// the user's "Ask Claude" / "Ask Codex" says so.
@MainActor
final class AssistantService {
    static let shared = AssistantService()

    /// Pieces of a reply gather for a beat and land as one change of
    /// `chatHistory`: every change re-reads the whole chat.
    static let streamBeat: TimeInterval = 1.0 / 30

    private let state: IslandState
    private let apple: ChatEngine
    private let claude: ChatEngine
    private let codex: ChatEngine
    private let system: AssistantSystem
    private let signIn: AssistantSignIn
    private let emote: (BotEmote) -> Void

    /// The question that last went unanswered, for "Ask Claude" / "Ask Codex".
    private var unanswered: (query: String, context: PromptContext?)?
    /// Private Cloud failed in this conversation: not tried again until a new chat.
    private var privateCloudDown = false
    /// The reply on its way, for lunaStatus to tag (`told`).
    private var landing: Landing?

    init(state: IslandState = .shared, apple: ChatEngine = AppleChatEngine(), claude: ChatEngine = ClaudeChatEngine(),
         codex: ChatEngine = CodexChatEngine(), system: AssistantSystem = LiveAssistantSystem(),
         signIn: AssistantSignIn = .shared, emote: ((BotEmote) -> Void)? = nil) {
        self.signIn = signIn
        self.state = state
        self.apple = apple
        self.claude = claude
        self.codex = codex
        self.system = system
        self.emote = emote ?? { state.buddy.emote($0) }
        (apple as? AppleChatEngine)?.told = { [weak self] in self?.told($0) }
    }

    // MARK: - Where a message goes

    /// The route a message with nothing long in it would take now: the badge before anything is sent.
    var nextRoute: AssistantRoute { route(query: "", context: nil) }

    private func route(query: String, context: PromptContext?) -> AssistantRoute {
        // Nothing to fit, as for the badge before a message: no need to ask the model its size.
        let fits = query.isEmpty && context == nil
            ? true
            : AppleChatEngine.fits(query: query, contextLength: Self.length(of: context), contextTokens: system.onDeviceTokens)
        return AssistantRouter.route(preference: state.assistantEngine, apple: system.apple,
                              privateCloud: privateCloudDown ? .unavailable : system.privateCloud,
                              privateCloudOn: state.usePrivateCloud, ready: system.ready, accounts: state.assistantAccounts,
                              fitsOnDevice: fits)
    }

    /// About how many characters a window or file adds to the prompt. A
    /// file Apple's engines cannot read adds nothing: it never goes to them.
    nonisolated static func length(of context: PromptContext?) -> Int {
        switch context {
        case nil: 0
        case let .window(app, title, url, text): app.count + title.count + (url?.count ?? 0) + 30 + (text?.text.count ?? 0)
        case let .file(name, url?) where AppleChatEngine.kind(of: url) == .text:
            name.count + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        case .file(let name, _): name.count
        }
    }

    // MARK: - What goes with a turn

    /// What of the context goes with a turn on this engine. A window's text
    /// reaches Claude or Codex only when the user chose it, or asked it ("Ask
    /// Claude"); Auto falling back to one sends the window's app and title
    /// alone. Apple's engines get it as they did.
    nonisolated static func context(_ context: PromptContext?, for engine: AssistantEngine,
                                    preference: AssistantPreference, claudeAsked: Bool) -> PromptContext? {
        guard let provider = AssistantProvider(engine: engine), preference != provider.preference, !claudeAsked,
              case let .window(app, title, url, text) = context, text != nil else { return context }
        return .window(appName: app, title: title, url: url)
    }

    /// The line under the chip while the next message would go to Claude
    /// without the window's text; nil when it goes whole.
    nonisolated static func withheldNote(_ context: PromptContext?, next engine: AssistantEngine?,
                                         preference: AssistantPreference) -> String? {
        guard let engine, Self.context(context, for: engine, preference: preference, claudeAsked: false) != context else {
            return nil
        }
        return textWithheld
    }

    nonisolated static let textWithheld = "Claude and Codex get this window's name, not its text, unless you choose them."

    // MARK: - A turn

    /// Luna Actions' router (`AskController.handle`): in Do, offered every
    /// typed message before the chat, it reads the request on the engine the
    /// chat would answer with and says whether it took it. A question it hands back.
    var actions: (@MainActor (String) async -> Bool)?
    /// In Ask, what Luna Actions make of a message without acting on it
    /// (`AskController.offer`): an action comes back as a DO line in the chat,
    /// handed over only on Show me (`showOffer`).
    var offer: (@MainActor (String) async -> ActionOffer)?
    /// Show me: the DO line's words to Luna Actions, which still show before
    /// anything moves.
    var showOffer: (@MainActor (String) async -> Void)?
    /// Whether Ask's view holds the island (`AskController.holdsIsland`): a
    /// reply landing then stays in the chat rather than taking the island.
    var askHoldsIsland: @MainActor () -> Bool = { false }
    /// Reads the window the chip names into the chat's context, for a
    /// message that points at it ("this"), before the turn
    /// (`readsFirst`). Nothing in the test host.
    var readPointed: @MainActor (IslandState, ReadWindowTool.Part) async -> Void = { state, part in
        _ = await ReadWindowTool.reading(part, from: ReadWindowTool.target(in: state), into: state)
    }

    /// Whether a message has the window read before its turn: one that
    /// points at it ("this", `Deixis`), with nothing held already (a file
    /// dropped is what "this" is, `NotchChat.holdsContent`), going to Apple
    /// — read first, the router weighs the text and Private Cloud can take
    /// what does not fit on the Mac — or to Claude or Codex the user chose,
    /// which have no readWindow of their own. Auto handing it to Claude or
    /// Codex reads nothing: they would get the app and title alone.
    nonisolated static func readsFirst(query: String, context: PromptContext?, engine: AssistantEngine,
                                       preference: AssistantPreference) -> Bool {
        guard Deixis.pointsAtWindow(query), !NotchChat.holdsContent(context) else { return false }
        return engine.isApple || !NotchChat.fallsBack(engine, preference: preference)
    }

    /// What Luna Actions made of a message in Ask.
    enum ActionOffer: Equatable, Sendable {
        /// A question: the chat answers it.
        case question
        /// Luna Actions took it (a refusal, said in Ask's own view).
        case taken
        /// Something to do: its DO line.
        case offer(NotchChat.Offer)
    }

    /// Sends what the user typed, with the window or file in view. In Ask,
    /// a message is offered to Luna Actions first, unless it comes back from
    /// there (`routeActions: false`): an action becomes a DO line, shown, not
    /// done. In Do it goes to them straight away: one they take is not the
    /// chat's. It is in the chat, and the chat waits, while it is read. With
    /// no engine, nothing could understand it, and the chat says why.
    /// `about` names what of Luna's own state a suggestion asks.
    func send(_ query: String, routeActions: Bool = true, about: LunaStatus.Topic? = nil) async {
        guard !state.chatWaiting else { return }
        let route = route(query: query, context: state.promptContext)
        let message = ChatMessage(role: .user, content: query)
        // In Do, a fresh chat shows the message only once Luna Actions hand
        // it back: in the chat, it grew the island to the session's height
        // on its way to Ask's.
        let held = routeActions && route.engine != nil && state.chatMode == .do && actions != nil && state.chatHistory.isEmpty
        if !held { state.chatHistory.append(message) }
        if routeActions, route.engine != nil {
            switch state.chatMode {
            case .do:
                if let actions {
                    state.chatWaiting = true
                    let taken = await actions(query)
                    state.chatWaiting = false
                    // Ask's now, on the island: not a turn of the chat's.
                    if taken {
                        state.chatHistory.removeAll { $0.id == message.id }
                        return
                    }
                    if held { state.chatHistory.append(message) }
                }
            case .ask:
                if let offer {
                    state.chatWaiting = true
                    let read = await offer(query)
                    state.chatWaiting = false
                    switch read {
                    case .question: break
                    case .taken:
                        state.chatHistory.removeAll { $0.id == message.id }
                        return
                    case .offer(let o):
                        state.chatHistory.append(ChatMessage(role: .assistant, content: "", offer: o))
                        return
                    }
                }
            }
        }
        switch route {
        case .unavailable(let reason):
            state.chatError = reason.message
            state.chatAskOther = nil
        case .engine(var engine, var notice):
            if Self.readsFirst(query: query, context: state.promptContext, engine: engine, preference: state.assistantEngine) {
                // The chat waits from here: Send, ⏎ and ⌘N with it.
                state.chatWaiting = true
                state.stateOverride = .thinking
                await readPointed(state, Deixis.part(for: query))
                // Apple's, routed again with what was read: a page too long
                // for the Mac goes whole to Private Cloud, not cut on device.
                if engine.isApple, case let .engine(again, n) = self.route(query: query, context: state.promptContext),
                   again.isApple {
                    (engine, notice) = (again, n)
                }
            }
            await run(query: query, context: state.promptContext, on: engine, notice: notice, about: about)
        }
    }

    /// Show me, on a DO line: its words to Luna Actions.
    func show(_ offer: NotchChat.Offer) async {
        await showOffer?(offer.words)
    }

    /// "Ask Claude ↻" under a reply: its question again, to another engine.
    /// The user asked, so the window's text goes with it (`claudeAsked`).
    func retry(_ reply: ChatMessage.ID) async {
        guard !state.chatWaiting, let at = state.chatHistory.firstIndex(where: { $0.id == reply }),
              let answered = state.chatHistory[at].engine,
              let question = state.chatHistory[..<at].last(where: { $0.role == .user }),
              let other = NotchChat.other(than: answered, ready: system.ready, appleAvailable: system.apple == .available)
        else { return }
        await run(query: question.content, context: state.promptContext, on: other, notice: nil, claudeAsked: true,
                  about: state.chatHistory[at].about)
    }

    /// Who would answer "Ask … ↻" under a reply from `engine`.
    func other(than engine: AssistantEngine) -> AssistantEngine? {
        NotchChat.other(than: engine, ready: system.ready, appleAvailable: system.apple == .available)
    }

    /// The engines the menu offers now.
    func engines(privateCloudSupported: Bool) -> [NotchChat.Engine] {
        NotchChat.engines(apple: system.apple, privateCloudSupported: privateCloudSupported, privateCloudOn: state.usePrivateCloud,
                          ready: system.ready, accounts: state.assistantAccounts, chosen: state.assistantEngine)
    }

    /// lunaStatus told a topic during the turn under way.
    func told(_ topic: LunaStatus.Topic) {
        guard let landing else { return }
        landing.about = landing.about == nil || landing.about == topic ? topic : .everything
    }

    nonisolated static func hasText(_ context: PromptContext?) -> Bool {
        if case .window(_, _, _, _?) = context { return true }
        return false
    }

    /// What the engine saw of the context sent, for the footer: the whole of
    /// it, or the app and title alone.
    nonisolated static func saw(_ sent: PromptContext?) -> NotchChat.Saw? {
        switch sent {
        case let .window(_, title, url, text?):
            _ = text
            return .whole(NotchChat.thing(isBrowser: url != nil, title: title))
        // The app and title alone: what Claude or Codex get in Auto.
        case .window: return .nameOnly
        case .file: return .whole(.file)
        case nil: return nil
        }
    }

    /// Who an unanswered question can go to instead: Claude, then Codex, whichever is set up.
    private var other: AssistantEngine? { AssistantProvider.allCases.first(where: system.ready.contains)?.engine }

    /// Sends the question that went unanswered to Claude or Codex, at the user's click.
    func askOther() async {
        guard let (query, context) = unanswered, let other, !state.chatWaiting else { return }
        await run(query: query, context: context, on: other, notice: nil, claudeAsked: true)
    }

    private func run(query: String, context: PromptContext?, on engine: AssistantEngine, notice: AssistantNotice?,
                     claudeAsked: Bool = false, about: LunaStatus.Topic? = nil) async {
        state.chatError = nil
        state.chatAskOther = nil
        state.chatWaiting = true
        state.stateOverride = .thinking
        defer {
            state.chatWaiting = false
            if state.stateOverride == .thinking { state.stateOverride = nil }
        }
        var engine = engine, notice = notice
        let began = Date()
        while true {
            do {
                let sent = Self.context(context, for: engine, preference: state.assistantEngine, claudeAsked: claudeAsked)
                let turn = ChatTurn(query: query, context: sent, engine: engine, persona: persona)
                let mood = try await stream(turn, notice: notice, about: about, began: began, sent: sent)
                unanswered = nil
                if !askHoldsIsland() { state.setView(.prompt) }
                emote(mood?.emote ?? .happy)
                return
            } catch ChatEngineError.privateCloudQuota(let reset) where engine == .privateCloud {
                (engine, notice) = (.onDevice, .privateCloudQuota(resetDate: reset))
            } catch ChatEngineError.privateCloudUnavailable where engine == .privateCloud {
                privateCloudDown = true
                engine = .onDevice
            } catch {
                unanswered = (query, context)
                state.chatError = error.localizedDescription
                state.chatAskOther = engine.isApple ? other : nil
                return
            }
        }
    }

    /// Streams one reply into the chat, a beat at a time. A reply that
    /// fails takes its half-said message with it.
    private func stream(_ turn: ChatTurn, notice: AssistantNotice?, about: LunaStatus.Topic?, began: Date,
                        sent: PromptContext?) async throws -> BuddyReply.Mood? {
        let reply = Landing(engine: turn.engine, notice: notice?.message)
        // What of Luna it told: only Apple's lunaStatus knows Luna's state,
        // so Claude's or Codex's answer has no Inbox rows under it.
        reply.about = turn.engine.isApple ? about : nil
        landing = reply
        defer { if landing === reply { landing = nil } }
        do {
            for try await chunk in engine(for: turn.engine).stream(turn) {
                reply.latest = chunk.text
                reply.mood = chunk.mood ?? reply.mood
                guard reply.beat == nil else { continue }
                reply.beat = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(Self.streamBeat))
                    guard !Task.isCancelled else { return }
                    reply.beat = nil
                    self?.land(reply, done: false)
                }
            }
            reply.beat?.cancel()
            guard !reply.text.isEmpty else { throw ChatEngineError.failed("The reply was empty.") }
        } catch {
            reply.beat?.cancel()
            if let id = reply.message { state.chatHistory.removeAll { $0.id == id } }
            throw error
        }
        reply.seconds = Date().timeIntervalSince(began)
        // readWindow read the window during the turn: the engine saw it.
        reply.saw = Self.saw(Self.hasText(state.promptContext) && !Self.hasText(sent) && turn.engine.isApple
                             ? state.promptContext : sent)
        land(reply, done: true)
        return reply.mood
    }

    private func engine(for engine: AssistantEngine) -> ChatEngine {
        switch engine {
        case .onDevice, .privateCloud: apple
        case .claude: claude
        case .codex: codex
        }
    }

    /// The reply so far into its message: one change of `chatHistory`.
    private func land(_ reply: Landing, done: Bool) {
        if let id = reply.message, let index = state.chatHistory.firstIndex(where: { $0.id == id }) {
            var message = state.chatHistory[index]
            message.content = reply.text
            message.isStreaming = !done
            if done { (message.about, message.seconds, message.saw) = (reply.about, reply.seconds, reply.saw) }
            state.chatHistory[index] = message
        } else {
            var message = ChatMessage(role: .assistant, content: reply.text, engine: reply.engine,
                                      notice: reply.notice, isStreaming: !done)
            if done { (message.about, message.seconds, message.saw) = (reply.about, reply.seconds, reply.saw) }
            reply.message = message.id
            state.chatHistory.append(message)
        }
    }

    private var persona: ChatPersona {
        ChatPersona(buddy: state.buddySettings.buddy,
                    userName: NSFullUserName().split(separator: " ").first.map(String.init) ?? "")
    }

    // MARK: - Around the turns

    /// A new chat: every engine forgets its conversation.
    func resetConversations() {
        apple.reset()
        claude.reset()
        codex.reset()
        unanswered = nil
        privateCloudDown = false
    }

    /// The Chat tab came into view: the on-device model gets ready, when it is the one that will answer.
    func prewarm() {
        // A subscription's sign-in may have changed since it was last asked.
        if state.assistantAccounts.claude == .subscription || state.assistantAccounts.codex == .subscription {
            signIn.refresh()
        }
        guard nextRoute.engine == .onDevice else { return }
        apple.prewarm(for: persona)
    }
}

/// One reply on its way into the chat.
@MainActor
private final class Landing {
    let engine: AssistantEngine
    let notice: String?
    /// The reply so far, as the engine last gave it.
    var latest = ""
    var mood: BuddyReply.Mood?
    /// The beat to come, while pieces gather.
    var beat: Task<Void, Never>?
    /// Its message in the chat, once it has one.
    var message: ChatMessage.ID?
    /// What of Luna's state it told, how long it took, what it saw.
    var about: LunaStatus.Topic?
    var seconds: Double?
    var saw: NotchChat.Saw?

    init(engine: AssistantEngine, notice: String?) {
        self.engine = engine
        self.notice = notice
    }

    var text: String { latest.trimmingCharacters(in: .whitespacesAndNewlines) }
}
