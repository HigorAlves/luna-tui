import Foundation

/// One turn of a Claude Code conversation.
struct ConversationMessage: Identifiable, Equatable {
    enum Role: Equatable { case user, assistant }

    let id: String
    let role: Role
    let text: String
    let timestamp: Date
    var hasAttachments: Bool = false
}

/// Reads the live conversation out of Claude Code's own transcript.
///
/// The transcript is the only place the actual text exists — hooks carry tool
/// names and prompts, never the assistant's replies. Reading is incremental by
/// byte offset, and resets when a file shrinks, which is what compaction does.
///
/// Nothing is sent anywhere; this is a file Claude Code already wrote.
final class ConversationReader: @unchecked Sendable {
    static let shared = ConversationReader()

    /// Turns kept per session.
    static let maxMessages = 40

    private let queue = DispatchQueue(label: "dev.higoralves.Luna.conversation", qos: .utility)
    private var offsets: [String: Int] = [:]
    /// The transcripts read for each session, so their offsets go when it does.
    private var paths: [String: Set<String>] = [:]
    /// What a session's reads carry home. `forget` takes it away, so a read
    /// still out when the session ends finds none, or a later session's, and
    /// is dropped.
    @MainActor private var tickets: [String: UUID] = [:]

    private let island: @MainActor () -> IslandState

    private init(island: @escaping @MainActor () -> IslandState = { .shared }) { self.island = island }

    /// Reads anything new in `path` and appends it to the session's thread.
    @MainActor
    func refresh(sessionId: String, transcriptPath: String) {
        guard !transcriptPath.isEmpty else { return }
        let ticket = tickets[sessionId] ?? UUID()
        tickets[sessionId] = ticket
        queue.async { [weak self] in
            guard let self else { return }
            let (messages, names) = self.readNew(sessionId: sessionId, path: transcriptPath)
            guard !messages.isEmpty || names != SessionName.Names() else { return }
            Task { @MainActor in
                // The session ended while this was out. Its conversation is
                // gone; this used to put it back, with nothing left to remove it.
                guard self.tickets[sessionId] == ticket else { return }
                // Its names, the newest read: the user's (`/rename`) and Claude Code's.
                if names != SessionName.Names() {
                    var known = self.island().sessionNames[sessionId] ?? .init()
                    if let ai = names.ai { known.ai = ai }
                    if let custom = names.custom { known.custom = custom }
                    if self.island().sessionNames[sessionId] != known { self.island().sessionNames[sessionId] = known }
                }
                guard !messages.isEmpty else { return }
                var thread = self.island().conversations[sessionId] ?? []
                let known = Set(thread.map(\.id))
                thread.append(contentsOf: messages.filter { !known.contains($0.id) })
                if thread.count > Self.maxMessages {
                    thread.removeFirst(thread.count - Self.maxMessages)
                }
                self.island().conversations[sessionId] = thread
            }
        }
    }

    /// The session is over: its offsets go — they were kept for as long as
    /// Luna ran, one per transcript ever seen — and a read still out is
    /// dropped when it lands.
    @MainActor
    func forget(sessionId: String) {
        tickets[sessionId] = nil
        self.island().sessionNames[sessionId] = nil
        queue.async { [weak self] in
            guard let self else { return }
            for path in self.paths.removeValue(forKey: sessionId) ?? [] { self.offsets[path] = nil }
        }
    }

    private func readNew(sessionId: String, path: String) -> ([ConversationMessage], SessionName.Names) {
        paths[sessionId, default: []].insert(path)
        let url = URL(fileURLWithPath: path)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ([], .init()) }
        defer { try? handle.close() }

        let size = Int((try? handle.seekToEnd()) ?? 0)
        let seen = offsets[path] ?? 0
        // Compaction rewrites the transcript shorter — start over rather than
        // reading from a now-meaningless offset.
        let from = size < seen ? 0 : seen
        guard size > from else { offsets[path] = size; return ([], .init()) }

        try? handle.seek(toOffset: UInt64(from))
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return ([], .init()) }
        offsets[path] = size

        let text = String(decoding: data, as: UTF8.self)
        return (text.split(separator: "\n").compactMap { Self.parse(String($0)) }, SessionName.names(inTranscript: text))
    }

    /// Forget a session's position, so the next refresh re-reads from the top.
    func reset(path: String) { queue.async { self.offsets[path] = 0 } }

    /// Test hook: how far `path` has been read, once every read asked for is done.
    func offset(forPath path: String) -> Int? { queue.sync { offsets[path] } }

    // MARK: - Parsing (pure)

    /// Pulls a conversation turn out of one transcript line, or nil if the line
    /// is not one.
    ///
    /// A transcript holds far more than the conversation: tool results, system
    /// turns, thinking blocks, file snapshots, queue operations. All of it is
    /// shaped like a message, so each exclusion below is deliberate.
    static func parse(_ line: String) -> ConversationMessage? {
        guard let data = line.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String,
              let uuid = root["uuid"] as? String,
              let message = root["message"] as? [String: Any]
        else { return nil }

        // Instructions injected on the user's behalf — skills, reminders. Never
        // something the person typed.
        if root["isMeta"] as? Bool == true { return nil }
        if message["model"] as? String == "<synthetic>" { return nil }

        let role: ConversationMessage.Role
        switch type {
        case "user":      role = .user
        case "assistant": role = .assistant
        default:          return nil
        }

        var parts: [String] = []
        var hasAttachments = false

        if let text = message["content"] as? String {
            parts.append(text)
        } else if let blocks = message["content"] as? [[String: Any]] {
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    if let t = block["text"] as? String { parts.append(t) }
                case "image":
                    hasAttachments = true
                // thinking, tool_use and tool_result are machinery, not conversation.
                default:
                    continue
                }
            }
        }

        var text = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // Slash commands and interrupt markers are echoed into the transcript
        // as user turns but are not things the person said.
        if text.hasPrefix("<command-name>") || text.hasPrefix("<local-command") { return nil }
        if text.hasPrefix("[Request interrupted") { return nil }
        if text.hasPrefix("Caveat: The messages below") { return nil }

        // System reminders ride along inside otherwise-real turns.
        if let r = text.range(of: "<system-reminder>") {
            text = String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
        }

        return ConversationMessage(
            id: uuid,
            role: role,
            text: text,
            timestamp: UsageTracker.dayDate(fromISO: root["timestamp"] as? String ?? "") ?? Date(),
            hasAttachments: hasAttachments
        )
    }
}
