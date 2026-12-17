import Foundation
import FoundationModels

/// One item as the model reads it: where, who, what, and the thread before it.
struct ChatSortInput: Equatable, Sendable {
    var id: String
    /// "#incidents", "DM".
    var place: String
    var author: String
    var isBot: Bool
    var text: String
    var context: [String]
    var mentionsYou: Bool
}

/// What the model says of one item: a priority, what it is, whether it asks
/// you for a reply, a one-line summary, why, and a short draft reply.
struct ChatSortVerdict: Equatable, Sendable {
    var priority: ChatPriority
    var category: ChatCategory
    var expectsReply: Bool
    var summary: String
    var why: String
    var draft: String?
}

/// Sorts what the rules don't decide. Injected: tests pass a fake, and the
/// test host gets no model.
protocol ChatSorting: Sendable {
    /// Verdicts by item id; one the model skipped, or a batch that failed,
    /// is simply absent (the inbox tries it again, a few times). Throws only
    /// when nothing could be sorted at all (the model unavailable).
    func sort(_ items: [ChatSortInput], me: String) async throws -> [String: ChatSortVerdict]
}

/// Sort the rest (Settings → Chat, Teams'): Apple's on-device model, on this Mac,
/// only with that tool's switch on. Never Claude or
/// Codex, never in the test host. Unavailable → the rules alone.
struct AppleChatSorter: ChatSorting {
    /// The most items one call carries.
    static let batch = 6
    /// Each message cut to this many characters, each message before it to `contextLimit`.
    static let textLimit = 400
    static let contextLimit = 160
    /// The on-device model's whole window, in tokens: instructions, the
    /// list, the schema and the answer share it.
    static let contextWindow = 4_096
    /// What one call's list may take of it (`ContextBudget`'s 40 %): the
    /// instructions, the verdicts' schema and six answers take the rest.
    static var promptBudget: Int { ContextBudget.tokens(forContext: contextWindow) }
    /// Whose messages these are: "Microsoft Teams'".
    var tool: String

    @Generable
    struct Verdict {
        @Guide(description: "The item's number in the list, from 1")
        var number: Int
        @Guide(description: "P0 (an outage, a blocker, someone stuck now), P1 (today), P2 (this week) or P3 (whenever)")
        var priority: String
        @Guide(description: "One of: blocker, decision, question, request, fyi, social, automated")
        var category: String
        @Guide(description: "True only when the message asks the user something or waits for their answer")
        var expectsReply: Bool
        @Guide(description: "The message in at most twelve words, plain")
        var summary: String
        @Guide(description: "Why that priority, in at most ten words")
        var why: String
        @Guide(description: "A short reply the user could send, in their voice, or empty when none is needed")
        var draft: String
    }

    @Generable
    struct Verdicts {
        var items: [Verdict]
    }

    enum Failure: LocalizedError {
        case unavailable, tests
        var errorDescription: String? {
            switch self {
            case .unavailable: "Sorting needs Apple Intelligence on this Mac."
            case .tests: "No model in the test host."
            }
        }
    }

    nonisolated static func prompt(_ items: [ChatSortInput]) -> String {
        items.enumerated().map { i, item in
            var lines = ["\(i + 1). \(item.place), from \(item.author)\(item.isBot ? " (an app)" : "")\(item.mentionsYou ? ", mentions you" : "")"]
            for c in item.context.suffix(3) { lines.append("   Before: " + String(c.replacingOccurrences(of: "\n", with: " ").prefix(contextLimit))) }
            let t = item.text.replacingOccurrences(of: "\n", with: " ")
            lines.append("   Message: " + (t.count > textLimit ? String(t.prefix(textLimit)) + "…" : t))
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// The items in calls that fit: six at most, and no more than the
    /// prompt's budget by `ContextBudget`'s estimate; an item alone over it
    /// (its text is already cut) goes alone.
    nonisolated static func chunks(_ items: [ChatSortInput], maxItems: Int = batch, maxTokens: Int = promptBudget) -> [[ChatSortInput]] {
        var out: [[ChatSortInput]] = []
        var chunk: [ChatSortInput] = []
        for item in items {
            let next = chunk + [item]
            if !chunk.isEmpty && (next.count > maxItems || ContextBudget.estimate(prompt(next)) > maxTokens) {
                out.append(chunk)
                chunk = [item]
            } else {
                chunk = next
            }
        }
        if !chunk.isEmpty { out.append(chunk) }
        return out
    }

    /// An error's case, never its words: a model's error can carry the prompt.
    nonisolated static func caseName(_ error: Error) -> String {
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return String(describing: type(of: error)) }
        // A case with a payload is its label; one without prints as its name.
        return mirror.children.first?.label ?? String(describing: error)
    }

    func sort(_ items: [ChatSortInput], me: String) async throws -> [String: ChatSortVerdict] {
        guard !HookServer.isTestHost else { throw Failure.tests }
        guard SystemLanguageModel.default.availability == .available else { throw Failure.unavailable }
        var out: [String: ChatSortVerdict] = [:]
        var failed: [String] = []
        for chunk in Self.chunks(items) {
            let session = LanguageModelSession(model: .default, instructions: """
                You sort a person's \(tool) messages for them. Their name is \(me). For each message say how urgent it is \
                for \(me), what kind of message it is, whether it waits for \(me)'s answer, a short summary and why. \
                Be calm: most messages are P2 or P3. Never invent facts.
                """)
            do {
                let reply = try await session.respond(to: "Sort these messages:\n\(Self.prompt(chunk))", generating: Verdicts.self)
                for v in reply.content.items {
                    guard chunk.indices.contains(v.number - 1), let verdict = Self.verdict(v) else { continue }
                    out[chunk[v.number - 1].id] = verdict
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One batch's failure leaves the others sorted; its items are tried again later.
                failed.append(Self.caseName(error))
            }
        }
        if !failed.isEmpty {
            HookServer.writeLog("\(tool): \(failed.count) of the sort's batches failed (\(Set(failed).sorted().joined(separator: ", ")))")
        }
        return out
    }

    nonisolated static func verdict(_ v: Verdict) -> ChatSortVerdict? {
        guard let p = ChatPriority(rawValue: v.priority.trimmingCharacters(in: .whitespaces).uppercased()) else { return nil }
        let category = ChatCategory(rawValue: v.category.trimmingCharacters(in: .whitespaces).lowercased()) ?? .fyi
        let draft = v.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return ChatSortVerdict(priority: p, category: category, expectsReply: v.expectsReply,
                               summary: ChatItems.firstLine(v.summary), why: ChatItems.firstLine(v.why, max: 80),
                               draft: draft.isEmpty ? nil : draft)
    }
}
