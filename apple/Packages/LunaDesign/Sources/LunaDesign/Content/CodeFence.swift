import Foundation

/// A code fence's info string read: its language and the file and line it quotes.
public struct CodeFence: Equatable, Sendable {
    public var language: String?
    public var location: String?

    public init(language: String? = nil, location: String? = nil) {
        self.language = language
        self.location = location
    }

    /// "swift · HookServer.swift:413": the code block's header.
    public var header: String { [language, location].compactMap { $0 }.joined(separator: " · ") }

    /// A fence's info string: its first word the language, a `file:line` (or `file:12-20`) the place it quotes.
    public nonisolated static func parse(_ info: String?) -> CodeFence {
        var out = CodeFence()
        for (i, token) in (info ?? "").split(whereSeparator: \.isWhitespace).map(String.init).enumerated() {
            if out.location == nil, isLocation(token) { out.location = token }
            else if i == 0, !token.contains("=") { out.language = token }
        }
        return out
    }

    nonisolated private static func isLocation(_ token: String) -> Bool {
        guard let colon = token.lastIndex(of: ":") else { return false }
        let file = token[..<colon], line = token[token.index(after: colon)...]
        return (file.contains(".") || file.contains("/")) && !line.isEmpty
            && line.allSatisfy { $0.isNumber || $0 == "-" } && line.first?.isNumber == true
    }
}
