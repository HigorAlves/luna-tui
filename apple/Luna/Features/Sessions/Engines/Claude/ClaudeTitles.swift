import Foundation

/// A Claude Code session's names in its own transcript
/// (`~/.claude/projects/<folder>/<session id>.jsonl`): `ai-title`, Claude
/// Code's, and `custom-title`, what `/rename` sets. Luna reads them, and for
/// a session it runs appends the user's name as `/rename` does, so
/// `claude --resume` shows it. Only an existing transcript is ever touched;
/// nothing is created or rewritten, only one line appended on the user's ↩.
struct ClaudeTitles: Sendable {
    /// Claude Code's projects folder.
    let projects: URL

    static let live = ClaudeTitles(projects: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects"))

    /// The names are appended again as the work goes on: the end holds the latest.
    static let tail = 1 << 20

    /// The session's transcript, in whichever project folder holds it.
    func transcript(sessionId: String) -> URL? {
        // An id is a name, never a path.
        guard !sessionId.isEmpty, !sessionId.contains("/"), !sessionId.contains("..") else { return nil }
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.lazy.map { $0.appendingPathComponent("\(sessionId).jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func names(sessionId: String) -> SessionName.Names {
        guard let url = transcript(sessionId: sessionId) else { return .init() }
        return names(at: url)
    }

    /// The names in a transcript, read from its last megabyte.
    func names(at url: URL) -> SessionName.Names {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .init() }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(Self.tail) ? size - UInt64(Self.tail) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return SessionName.names(inTranscript: String(decoding: data, as: UTF8.self))
    }

    /// Appends the user's name as `/rename` writes it; false when there is no transcript.
    @discardableResult
    func write(_ title: String, sessionId: String) -> Bool {
        guard let url = transcript(sessionId: sessionId), let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seekToEnd()) != nil else { return false }
        return (try? handle.write(contentsOf: Data(SessionName.titleLine(title, sessionId: sessionId).utf8))) != nil
    }
}
