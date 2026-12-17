import Foundation

/// A two-key sequence in flight: the prefix (g or z), and whether the strip
/// of second keys shows yet. The delay is the caller's one-shot, named by a
/// token so one that outlives its prefix shows nothing.
struct KeyChord: Hashable, Sendable {
    /// How long a prefix waits before its keys show.
    static let delay: Duration = .milliseconds(400)

    enum Step: Hashable, Sendable {
        /// The prefix was taken: `delayPassed` with this token after `delay`.
        case waiting(Int)
        /// esc ended the sequence.
        case cleared
        /// The second key is none of the prefix's: what is.
        case unknown(String)
        /// The prefix is held down: nothing changes.
        case held
        case match(KeyMatch)
    }

    private(set) var prefix: KeyStroke?
    private(set) var showsStrip = false
    private var token = 0

    mutating func take(_ input: KeyInput, in table: KeyTable) -> Step {
        guard let prefix else {
            guard !input.option, !input.repeating, table.isPrefix(input.stroke) else { return .match(table.resolve(input)) }
            self.prefix = input.stroke
            token += 1
            return .waiting(token)
        }
        if input.repeating, input.stroke == prefix { return .held }
        clear()
        // ⌘W and the like are the window's whatever is in flight.
        if input.stroke.command { return .match(table.resolve(input)) }
        let match = table.resolve(prefix, input)
        guard match == .none else { return .match(match) }
        if input.stroke == KeyStroke(.escape) { return .cleared }
        let known = table.whichKey(prefix).map { prefix.keycap + $0.key }.joined(separator: ", ")
        return .unknown("\(prefix.keycap)\(input.stroke.keycap) is not a key here: \(known)")
    }

    mutating func delayPassed(_ token: Int) {
        if prefix != nil, token == self.token { showsStrip = true }
    }

    mutating func clear() {
        prefix = nil
        showsStrip = false
    }
}
