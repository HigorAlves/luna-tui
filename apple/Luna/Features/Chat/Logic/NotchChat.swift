import Foundation
import LunaCore
import BuddyEngine
import LunaDesign

/// The notch's Chat, decided (docs/design/island/island-redesign.html, "Chat";
/// the canvas's NotchChat board). Pure: what Luna knows goes in, the words,
/// the rows, the engines and the keys come out. The chat's privacy rules stay
/// where they are (`AssistantService.context`, `Deixis`, `AssistantRouter`):
/// this only says them.
enum NotchChat {

    // MARK: - Ask | Do

    /// Ask: the chat answers, and a message that is an action is offered to
    /// Luna Actions first, as a DO line. Do: the words go to Luna Actions'
    /// planner straight away, which still shows before it moves anything.
    enum Mode: String, CaseIterable, Sendable {
        case ask, `do`
        var label: String { self == .ask ? "Ask" : "Do" }
    }

    // MARK: - Dictation

    /// What a take for Chat's field (Talk to Chat, or ⌃⌥A while Chat shows)
    /// leaves in it: the words typed after the draft, one space between;
    /// nothing heard (a tap, silence) leaves the draft as it was. Never sent:
    /// ↩ does that, as for anything typed.
    nonisolated static func dictated(_ words: String?, into draft: String) -> String {
        guard let words = words?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return draft }
        guard let last = draft.last, !last.isWhitespace else { return draft + words }
        return draft + " " + words
    }

    // MARK: - What "this" would read

    /// The kind of thing in front, for the words: "Explain this file", "the page didn't fit".
    enum Thing: String, Equatable, Sendable {
        case file, page, window
    }

    /// A browser's window is a page; a window whose title ends in a file's
    /// name ("HookServer.swift") is a file; anything else a window.
    nonisolated static func thing(isBrowser: Bool, title: String) -> Thing {
        if isBrowser { return .page }
        let last = shortTitle(title)
        if let dot = last.lastIndex(of: "."), dot != last.startIndex {
            let ext = last[last.index(after: dot)...]
            if (1...6).contains(ext.count), ext.allSatisfy({ $0.isLetter || $0.isNumber }) { return .file }
        }
        return .window
    }

    /// The part of a window's title that names it: Xcode's "luna-notch — HookServer.swift" is "HookServer.swift".
    nonisolated static func shortTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.components(separatedBy: " — ").last?.trimmingCharacters(in: .whitespaces) ?? trimmed
    }

    /// The chip over a chat: what "this" would read, or what was read.
    struct Chip: Equatable, Sendable {
        /// "Xcode · HookServer.swift", "Read: Safari · “Swift concurrency migration guide”".
        let label: String
        /// "read if you say “this”", "not kept".
        let note: String
        /// The window's text (or a file) is in the conversation: the chip has × and stays on top.
        let read: Bool
    }

    static let readIfThis = "read if you say \u{201C}this\u{201D}"
    static let notKept = "not kept"

    /// The app, then the window's name: a page's title in quotes, a file's
    /// name, or a browser's host when there is no title. Only what the chip
    /// already holds: nothing is read to label it.
    nonisolated static func name(app: String, title: String, url: String?) -> String {
        let short = shortTitle(title)
        if !short.isEmpty { return url != nil ? "\(app) · \u{201C}\(short)\u{201D}" : "\(app) · \(short)" }
        if let host = url.flatMap({ URL(string: $0)?.host }) { return "\(app) · \(host)" }
        return app
    }

    /// The chip for the chat's context; with none, the app in front, named
    /// by the app alone (its window not yet asked about).
    nonisolated static func chip(context: PromptContext?, frontApp: String?) -> Chip? {
        switch context {
        case let .window(app, title, url, text?):
            _ = text
            return Chip(label: "Read: " + name(app: app, title: title, url: url), note: notKept, read: true)
        case let .window(app, title, url, nil):
            return Chip(label: name(app: app, title: title, url: url), note: readIfThis, read: false)
        case let .file(name, _):
            return Chip(label: name, note: "goes with your next message", read: true)
        case nil:
            guard let frontApp, !frontApp.isEmpty else { return nil }
            return Chip(label: frontApp, note: readIfThis, read: false)
        }
    }

    /// Words the chip says when "this" will not read the window.
    static let nameOnly = "Claude or Codex get its name only"
    static let notReadByThem = "Claude or Codex don't read it"
    static let notReadHere = "not read in this build"

    /// Auto handing the message to Claude or Codex, which the user did not
    /// choose: they get a window's app and title, never its text, and "this"
    /// reads nothing for them (`AssistantService.context`).
    nonisolated static func fallsBack(_ next: AssistantEngine?, preference: AssistantPreference) -> Bool {
        guard let next, let provider = AssistantProvider(engine: next) else { return false }
        return provider.preference != preference
    }

    /// The chip's note, true to what the next message does with the window:
    /// why a read was refused; that Claude or Codex will get its name only;
    /// that nothing here can read it; else "read if you say this", or "not
    /// kept" once read. `canRead` is false in the App Store build.
    nonisolated static func chipNote(context: PromptContext?, next: AssistantEngine?, preference: AssistantPreference,
                                     refusal: String?, canRead: Bool = true) -> String? {
        if let refusal { return refusal }
        switch context {
        case .file: return chip(context: context, frontApp: nil)?.note
        case .window(_, _, _, _?): return fallsBack(next, preference: preference) ? nameOnly : notKept
        case .window: return fallsBack(next, preference: preference) ? nameOnly : canRead ? readIfThis : notReadHere
        case nil: return fallsBack(next, preference: preference) ? notReadByThem : canRead ? readIfThis : notReadHere
        }
    }

    // MARK: - What "this" reads

    /// The chat already holds what "this" means: a window's text, read, or a
    /// file dropped to ask about. Then nothing is read: "this" never swaps a
    /// file for a window, nor reads a window twice.
    nonisolated static func holdsContent(_ context: PromptContext?) -> Bool {
        switch context {
        case .file, .window(_, _, _, _?): true
        case .window, nil: false
        }
    }

    /// The window "this" reads: the one the chip names, and only it. Nothing
    /// while the chat holds a file or a window's text. A window named with
    /// no target reads nothing — never the app in front now, which may not
    /// be the one the chip says. With no context, the chip names the app in
    /// front, and that is the one read.
    nonisolated static func readTarget(context: PromptContext?, named: PromptTarget?, front: PromptTarget?) -> PromptTarget? {
        switch context {
        case .file, .window(_, _, _, _?): nil
        case let .window(app, _, _, nil): named?.app.name == app ? named : nil
        case nil: front
        }
    }

    /// The chat leaving the island: a window named only is forgotten, so
    /// the next opening names the window in front then. What was read, and a
    /// file, stay with the conversation.
    nonisolated static func keptOnLeave(_ context: PromptContext?) -> PromptContext? {
        holdsContent(context) ? context : nil
    }

    // MARK: - Suggestions

    /// One of a fresh chat's three, picked with 1–3.
    struct Suggestion: Equatable, Sendable, Identifiable {
        var id: String { text }
        let symbol: String
        /// Its glyph's colour, by meaning; nil is the quiet white.
        let hex: String?
        let text: String
        /// What `lunaStatus` tells for it; nil for one about the window ("this").
        let topic: LunaStatus.Topic?
    }

    /// What the suggestions are drawn from: Luna's own state, as the island shows it.
    struct Facts: Equatable, Sendable {
        /// Everything in the Inbox (`NeedsYou`).
        var needsYou = 0
        /// The busiest session at work, by name.
        var working: String? = nil
        /// Minutes to the next event, within the next two hours.
        var nextEventMinutes: Double? = nil
        /// The user's open pull requests.
        var pullRequests = 0
        var focusRunning = false
        /// What is in front for "this"; nil with no window.
        var thing: Thing? = nil
        /// Apple answers the next message: only its `lunaStatus` knows Luna's
        /// own state, so a question about it is offered only then.
        var statusAnswers = true
        /// "this" reaches what answers: a dropped file always; a window not
        /// when Auto hands the message to Claude or Codex, nor in a build
        /// that cannot read one.
        var thisReads = true
    }

    static let most = 3

    /// Three suggestions: what Luna knows that matters most, then one about
    /// the window in front, which "this" reads only when it is sent.
    nonisolated static func suggestions(_ f: Facts) -> [Suggestion] {
        var state: [Suggestion] = []
        // Luna's own state, only when what answers knows it.
        if f.statusAnswers {
            if f.needsYou > 0 {
                state.append(Suggestion(symbol: "tray.fill", hex: NotchInk.needsYou, text: "What's waiting on me?", topic: .everything))
            }
            if let name = f.working {
                state.append(Suggestion(symbol: "sparkle", hex: NotchInk.working, text: "What is \(name) doing?", topic: .sessions))
            }
            if let m = f.nextEventMinutes, m <= 120 {
                state.append(Suggestion(symbol: "calendar", hex: NotchInk.calendar, text: "What's next on my calendar?", topic: .calendar))
            }
            if f.focusRunning {
                state.append(Suggestion(symbol: "timer", hex: NotchInk.focus, text: "How long is left in my focus?", topic: .focus))
            }
            if f.pullRequests > 0 {
                state.append(Suggestion(symbol: "arrow.triangle.pull", hex: nil, text: "Which pull requests need me?", topic: .pullRequests))
            }
        }
        // The window or file "this" means, only when it reaches what answers.
        let window: Suggestion? = (f.thisReads ? f.thing : nil).map { thing in
            switch thing {
            case .file: Suggestion(symbol: "doc.text", hex: nil, text: "Explain this file", topic: nil)
            case .page: Suggestion(symbol: "globe", hex: nil, text: "Summarize this page", topic: nil)
            case .window: Suggestion(symbol: "macwindow", hex: nil, text: "What's in this window?", topic: nil)
            }
        }
        let room = most - (window == nil ? 0 : 1)
        var out = Array(state.prefix(room))
        if out.count < room, f.statusAnswers {
            out.append(Suggestion(symbol: "sun.max", hex: nil, text: "What's on today?", topic: .everything))
        }
        if let window { out.append(window) }
        return Array(out.prefix(most))
    }

    // MARK: - Who answers

    /// How an engine is paid for, as its badge says.
    enum Badge: String, Equatable, Sendable {
        case privateToMac, free, apiKey, subscription

        var text: String {
            switch self {
            case .privateToMac: "PRIVATE"
            case .free: "FREE"
            case .apiKey: "API KEY"
            case .subscription: "SUBSCRIPTION"
            }
        }

        /// Its colour: green for private, amber for a key the user pays for,
        /// blue for a plan; free is white.
        var hex: String? {
            switch self {
            case .privateToMac: BotState.finished.hex
            case .free: nil
            case .apiKey: BotState.approval.hex
            case .subscription: BotState.working.hex
            }
        }

        init(_ access: AssistantAccess) { self = access == .apiKey ? .apiKey : .subscription }
    }

    /// One line of the engine menu.
    struct Engine: Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        /// Where your words go, in one line.
        let line: String
        let badge: Badge?
    }

    static let autoLine = "Apple first; Claude or Codex only if Apple can't, and then just the app and title"
    static let privateCloudId = "privateCloud"

    /// The engines to offer: Auto always; the rest only when they can answer
    /// now, or are the one chosen. Private Cloud is Auto's, for what does
    /// not fit on the Mac (`IslandState.usePrivateCloud`), and only on a system
    /// that has it. Claude and Codex say the access the user chose
    /// (`AssistantAccounts`), a key or a subscription.
    nonisolated static func engines(apple: AppleAvailability, privateCloudSupported: Bool, privateCloudOn: Bool,
                                    ready: Set<AssistantProvider>, accounts: AssistantAccounts,
                                    chosen: AssistantPreference) -> [Engine] {
        var out = [Engine(id: AssistantPreference.auto.rawValue, title: "Auto", line: autoLine, badge: nil)]
        if apple == .available || chosen == .onDevice {
            out.append(Engine(id: AssistantPreference.onDevice.rawValue, title: "On this Mac",
                              line: "Apple's on-device model · nothing leaves the Mac", badge: .privateToMac))
        }
        if privateCloudSupported, apple == .available {
            let on = privateCloudOn && chosen == .auto
            out.append(Engine(id: privateCloudId, title: "Apple Private Cloud",
                              line: "For questions too big for the Mac" + (on ? "" : " · off in Auto now"), badge: .free))
        }
        for provider in AssistantProvider.allCases where ready.contains(provider) || chosen == provider.preference {
            out.append(Engine(id: provider.preference.rawValue, title: provider.displayName,
                              line: line(provider, accounts[provider]), badge: Badge(accounts[provider])))
        }
        return out
    }

    /// Where Claude's or Codex's words go, by the access chosen.
    nonisolated static func line(_ provider: AssistantProvider, _ access: AssistantAccess) -> String {
        switch (provider, access) {
        case (.claude, .apiKey): "Anthropic's API, on your key (in the Keychain)"
        case (.claude, .subscription): "Claude Code's sign-in, on your Claude plan"
        case (.codex, .apiKey): "OpenAI's API, on your key (in the Keychain), not stored"
        case (.codex, .subscription): "The ChatGPT plan Codex is signed in with"
        }
    }

    /// What a pick in the menu sets: the preference, and Private Cloud for Auto.
    nonisolated static func pick(_ id: String, privateCloudOn: Bool) -> (preference: AssistantPreference, privateCloudOn: Bool)? {
        if id == privateCloudId { return (.auto, true) }
        return AssistantPreference(rawValue: id).map { ($0, privateCloudOn) }
    }

    /// The composer's chip: "Auto · on this Mac", or the engine chosen; the
    /// reply's composer shows the choice alone ("Auto").
    nonisolated static func chip(preference: AssistantPreference, next: AssistantEngine?, compact: Bool) -> String {
        let chosen = preference == .onDevice ? "On this Mac" : preference.displayName
        guard preference == .auto, !compact else { return chosen }
        guard let next else { return "Auto · no engine" }
        return "Auto · " + (next == .onDevice ? "on this Mac" : next == .privateCloud ? "Private Cloud" : next.displayName)
    }

    // MARK: - Under every reply

    /// What the engine saw of the window or the file.
    enum Saw: Equatable, Sendable {
        /// Its text (a window) or the file itself.
        case whole(Thing)
        /// Auto falling back to Claude or Codex: the app and title alone.
        case nameOnly
    }

    /// "0.8 s", "12 s", "1 m 05 s".
    nonisolated static func took(_ seconds: Double) -> String {
        if seconds < 9.95 { return String(format: "%.1f s", max(0.1, seconds)) }
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        return "\(s / 60) m \(String(format: "%02d", s % 60)) s"
    }

    /// Who answered, how fast, and — when Private Cloud, Claude or Codex saw
    /// the window — what it saw and why: "Apple Private Cloud · 2.1 s · the
    /// page didn't fit on the Mac".
    nonisolated static func footer(engine: AssistantEngine, seconds: Double?, saw: Saw?) -> String {
        var parts = [engine.displayName]
        if let seconds { parts.append(took(seconds)) }
        switch (engine, saw) {
        case (.privateCloud, .whole(let thing)?): parts.append("the \(thing.rawValue) didn't fit on the Mac")
        case (.privateCloud, _): parts.append("too long for the Mac")
        case (.claude, .nameOnly?), (.codex, .nameOnly?): parts.append("saw the app and title only")
        case (.claude, .whole(let thing)?), (.codex, .whole(let thing)?): parts.append("saw the \(thing.rawValue)")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    /// Who to ask instead, at the user's "Ask … ↻": Claude, then Codex, then
    /// the Mac, never the one that answered. Asked, so it follows the
    /// `claudeAsked` rules: the window's text goes with it.
    nonisolated static func other(than answered: AssistantEngine, ready: Set<AssistantProvider>,
                                  appleAvailable: Bool) -> AssistantEngine? {
        let offMac = AssistantProvider.allCases.filter(ready.contains).map(\.engine).filter { $0 != answered }
        if let first = offMac.first { return first }
        return !answered.isApple && appleAvailable ? .onDevice : nil
    }

    nonisolated static func askLabel(_ engine: AssistantEngine) -> String {
        "Ask \(engine == .onDevice ? "on this Mac" : engine.displayName) ↻"
    }

    // MARK: - An answer about Luna

    static let mostRows = 3

    /// The Inbox's rows under an answer about Luna: what waits for the
    /// topic asked, oldest first as the queue has them, three at most, and
    /// how many there are in all (for "Open all in Inbox ›").
    nonisolated static func rows(about topic: LunaStatus.Topic?, in entries: [InboxQueue.Entry]) -> (shown: [InboxQueue.Entry], all: Int) {
        guard let topic else { return ([], 0) }
        let fit: [InboxQueue.Entry]
        switch topic {
        case .everything: fit = entries
        case .sessions: fit = entries.filter { ![.review, .checks, .message].contains($0.kind) }
        case .pullRequests: fit = entries.filter { $0.kind == .review || $0.kind == .checks }
        case .calendar, .focus, .deploys, .desks: fit = []
        }
        return (Array(fit.prefix(mostRows)), fit.count)
    }

    // MARK: - An answer into work

    /// The things an answer lists, as tickets: its bullet or numbered lines,
    /// or what follows its colon ("Two things: mark …, and move …"). Two at
    /// least, six at most; an answer that lists nothing makes none.
    nonisolated static func tickets(from reply: String) -> [String] {
        let lines = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let listed = lines.compactMap(listItem)
        if listed.count >= 2 { return Array(listed.prefix(6)) }
        guard let colon = reply.firstIndex(of: ":") else { return [] }
        var rest = String(reply[reply.index(after: colon)...])
        if let end = rest.range(of: ". ") { rest = String(rest[..<end.lowerBound]) }
        let parts = rest.replacingOccurrences(of: ", and ", with: "\u{1F}").replacingOccurrences(of: "; ", with: "\u{1F}")
            .replacingOccurrences(of: ", ", with: "\u{1F}")
            .split(separator: "\u{1F}").map { tidy(String($0)) }.filter { $0.count >= 4 }
        return parts.count >= 2 ? Array(parts.prefix(6)) : []
    }

    private nonisolated static func listItem(_ line: String) -> String? {
        for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) { return tidy(String(line.dropFirst(bullet.count))) }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2 else { return nil }
        let after = line.dropFirst(digits.count)
        guard after.hasPrefix(". ") || after.hasPrefix(") ") else { return nil }
        return tidy(String(after.dropFirst(2)))
    }

    /// A ticket's title: trimmed, its first letter capital, no full stop.
    nonisolated static func tidy(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        while t.hasSuffix(".") || t.hasSuffix(";") || t.hasSuffix(",") { t.removeLast() }
        guard let first = t.first else { return t }
        return first.uppercased() + t.dropFirst()
    }

    nonisolated static func makeTickets(_ n: Int) -> String { "+ Make \(n) ticket\(n == 1 ? "" : "s") in Intake" }
    nonisolated static func keepTickets(_ n: Int) -> String { "Keep \(n) in Intake" }

    /// A ticket's notes: where it came from, the question and the answer.
    nonisolated static func ticketBrief(question: String, reply: String) -> String {
        "From Luna's chat.\n\nAsked: \(question)\n\n\(reply)"
    }

    /// What a new session is handed, in the window's composer: the answer's
    /// work, with the question it answered. Never sent by itself.
    nonisolated static func sessionText(question: String, reply: String) -> String {
        "\(reply)\n\n(From Luna's chat, asked: \u{201C}\(question)\u{201D})"
    }

    /// A project the conversation is about: the first whose name, or its
    /// folder's, is a word in what was said or what is in front. Only a
    /// project with a folder on this Mac can take a session.
    struct Project: Equatable, Sendable {
        let id: UUID
        let name: String
        /// Its folder's last component, when it has one on this Mac.
        var folderName: String? = nil
    }

    nonisolated static func project(in projects: [Project], hints: [String]) -> Project? {
        let words = Set(hints.flatMap { $0.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.map(String.init) })
        return projects.first { p in
            [p.name, p.folderName].compactMap { $0?.lowercased() }.contains { !$0.isEmpty && words.contains($0) }
        }
    }

    // MARK: - An action

    /// A message Luna Actions read as something to do, offered as a DO line
    /// first: the words, and what kind of thing it is.
    struct Offer: Equatable, Sendable {
        let words: String
        let phrase: String
    }

    /// "that's moving windows": what an action does, for its DO line.
    nonisolated static func phrase(_ intent: LunaRequest.Intent) -> String? {
        switch intent {
        case .arrange, .snap, .otherDisplay, .putBackDesk: "that's moving windows"
        case .saveDesk: "that's saving a desk"
        case .park: "that's parking windows"
        case .bringBack: "that's bringing windows back"
        case .startFocus: "that's starting a focus"
        case .stopFocus: "that's stopping your focus"
        case .undo: "that's undoing Luna's last change"
        case .question, .forbidden: nil
        }
    }

    // MARK: - Keys

    enum Key: Equatable, Sendable {
        /// 1–3: a fresh chat's suggestion.
        case pick(Int)
        /// ⌘N.
        case newChat
        /// ⏎ on an empty field under a DO line: Show me.
        case showMe
    }

    /// A key while the chat shows. The field keeps every other key: a digit
    /// picks only while the field is empty, and only when something can
    /// answer (`canAnswer`, as the rows are disabled without), ⏎ shows only
    /// with nothing typed.
    nonisolated static func key(code: UInt16, command: Bool, otherModifiers: Bool, draftEmpty: Bool,
                                suggestions: Int, hasHistory: Bool, offer: Bool, canAnswer: Bool) -> Key? {
        guard !otherModifiers else { return nil }
        if command { return code == 45 && hasHistory ? .newChat : nil }
        guard draftEmpty else { return nil }
        if let i = [18: 0, 19: 1, 20: 2][code], !hasHistory, canAnswer, i < suggestions { return .pick(i) }
        if (code == 36 || code == 76), offer { return .showMe }
        return nil
    }
}
