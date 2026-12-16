import Foundation
import FoundationModels

/// What a writing call needs besides the text.
struct WritingContext: Equatable, Sendable {
    /// The text's language (BCP-47), from `NLLanguageRecognizer`; nil when unsure.
    var language: String?
    var englishVariant: WritingSettings.EnglishVariant
    /// `.onDevice` or `.privateCloud`: writing never goes to Claude.
    var engine: AssistantEngine

    /// The language's English name, for the instructions.
    var languageName: String? {
        language.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
    }

    var isEnglish: Bool { language.map { $0.hasPrefix("en") } ?? true }
}

struct ModelCorrection: Equatable, Sendable {
    var corrected: String
    var tone: [String]
}

/// Why a change was made, as the model words it.
struct ModelExplanation: Equatable, Sendable {
    var kind: FixKind
    var why: String
    var rule: String
}

struct Lesson: Equatable, Sendable {
    var rule: String
    var title: String
    var text: String
    var drills: [String]
    var answers: [String]
}

/// The model behind Write with Luna. Apple's in the app; a fake in tests.
@MainActor
protocol WritingModel: AnyObject {
    /// The text, corrected; the fixes are read off the difference.
    func correct(_ text: String, context: WritingContext) async throws -> ModelCorrection
    /// Why each change was made, by its index in `changes`.
    func explain(_ changes: [(original: String, replacement: String)], in text: String,
                 context: WritingContext) async throws -> [Int: ModelExplanation]
    /// `target` is the language code Translate writes in.
    func rewrite(_ text: String, tone: Tone, target: String?, context: WritingContext) async throws -> String
    /// Punctuation and capitals for speech turned into text; the words stay.
    func tidy(_ transcript: String, context: WritingContext) async throws -> String
    func coach(_ transcript: String, context: WritingContext) async throws -> (better: String, tip: String)
    func lesson(rule: String, example: String?, context: WritingContext) async throws -> Lesson
}

/// Apple's models: on this Mac, or Private Cloud Compute on macOS 27. One
/// fresh session per call: an edit carries no conversation.
@MainActor
final class AppleWritingModel: WritingModel {
    /// Sessions built, which the test host keeps at zero.
    private(set) var sessionsMade = 0

    func correct(_ text: String, context: WritingContext) async throws -> ModelCorrection {
        let reply = try await respond(text, Corrected.self, context, instructions: Self.proofreadInstructions(context))
        return ModelCorrection(corrected: reply.text, tone: reply.tone.map { $0.lowercased() })
    }

    func explain(_ changes: [(original: String, replacement: String)], in text: String,
                 context: WritingContext) async throws -> [Int: ModelExplanation] {
        guard !changes.isEmpty else { return [:] }
        let reply = try await respond(Self.explainPrompt(changes, in: text), Explanations.self, context,
                                      instructions: Self.explainInstructions(context))
        var out: [Int: ModelExplanation] = [:]
        for item in reply.items where changes.indices.contains(item.number - 1) {
            out[item.number - 1] = ModelExplanation(kind: FixKind(rawValue: item.kind.rawValue) ?? .grammar, why: item.why,
                                                    rule: item.rule.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    func rewrite(_ text: String, tone: Tone, target: String?, context: WritingContext) async throws -> String {
        let instructions = Self.rewriteInstructions(tone: tone, target: target, context: context)
        return try await respond(text, RewriteResult.self, context, instructions: instructions).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func tidy(_ transcript: String, context: WritingContext) async throws -> String {
        try await respond(transcript, RewriteResult.self, context, instructions: Self.tidyInstructions(context)).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func coach(_ transcript: String, context: WritingContext) async throws -> (better: String, tip: String) {
        let reply = try await respond(transcript, SpokenCoaching.self, context, instructions: Self.coachInstructions(context))
        return (reply.better, reply.tip)
    }

    func lesson(rule: String, example: String?, context: WritingContext) async throws -> Lesson {
        let prompt = "Rule: \(rule)" + (example.map { "\nA sentence where the writer made this mistake: \($0)" } ?? "")
        let draft = try await respond(prompt, LessonDraft.self, context, instructions: Self.lessonInstructions(context))
        let count = min(draft.drills.count, draft.answers.count)
        return Lesson(rule: rule, title: draft.title, text: draft.rule,
                      drills: Array(draft.drills.prefix(count)), answers: Array(draft.answers.prefix(count)))
    }

    // MARK: - A call

    private func respond<Content: Generable>(_ prompt: String, _ type: Content.Type, _ context: WritingContext,
                                             instructions: String) async throws -> Content {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        do {
            let session = try makeSession(context, instructions: instructions)
            return try await session.respond(to: prompt, generating: type).content
        } catch {
            throw AppleChatEngine.mapped(error)
        }
    }

    private func makeSession(_ context: WritingContext, instructions: String) throws -> LanguageModelSession {
        sessionsMade += 1
        if context.engine == .privateCloud {
            guard #available(macOS 27, *) else { throw ChatEngineError.privateCloudUnavailable }
            return LanguageModelSession(model: PrivateCloudComputeLanguageModel(), tools: [], instructions: instructions)
        }
        return LanguageModelSession(model: .default, tools: [], instructions: instructions)
    }

    // MARK: - What the model is told

    nonisolated static func languageLine(_ context: WritingContext) -> String {
        guard let name = context.languageName else { return "Answer in the text's own language, and never translate it." }
        var line = "The text is in \(name): write every reason in \(name), and never translate the text."
        if context.isEnglish {
            line += context.englishVariant == .uk ? " Use British spelling." : " Use American spelling."
        }
        return line
    }

    nonisolated static func proofreadInstructions(_ context: WritingContext) -> String {
        """
        You are a careful proofreader. Correct every mistake in the user's text: spelling, grammar, \
        capitalization, punctuation, and words that are wrong for a native speaker. Keep the writer's \
        exact words, voice and meaning everywhere else: do not rephrase what is already correct. \
        \(languageLine(context)) When the text is fine, return it unchanged.
        """
    }

    nonisolated static func explainInstructions(_ context: WritingContext) -> String {
        """
        You explain proofreading changes to a language learner. For each numbered change, say what kind \
        of change it is, why it was made in one short sentence, and name the rule in a few words. \
        \(languageLine(context))
        """
    }

    nonisolated static func explainPrompt(_ changes: [(original: String, replacement: String)], in text: String) -> String {
        let list = changes.enumerated().map { "\($0.offset + 1). \"\($0.element.original)\" → \"\($0.element.replacement)\"" }
        return "Text: \(text)\n\nChanges:\n" + list.joined(separator: "\n")
    }

    nonisolated static func rewriteInstructions(tone: Tone, target: String?, context: WritingContext) -> String {
        var text = tone.instruction
        if tone == .translate {
            let name = target.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) } ?? "English"
            text = "Translate the text into \(name) as a native speaker would write it, not word for word."
        } else {
            text += " " + languageLine(context)
        }
        return text + """
         Keep the meaning. Never add names, numbers, dates, places or promises the text does not have. \
        Reply with the rewritten text only.
        """
    }

    nonisolated static func tidyInstructions(_ context: WritingContext) -> String {
        """
        This is speech turned into text. Add punctuation and capital letters, remove filler words used as \
        fillers (like, you know, I mean), and fix obvious grammar slips. Keep every other word: do not \
        rephrase, shorten or add anything. \(languageLine(context))
        """
    }

    nonisolated static func coachInstructions(_ context: WritingContext) -> String {
        """
        You are a friendly speaking coach. The user said this out loud. Write what they said, said better: \
        the same meaning and the same facts, in short clear sentences they can say aloud. Then give one \
        practical tip about how they spoke. Never add facts. \(languageLine(context))
        """
    }

    nonisolated static func lessonInstructions(_ context: WritingContext) -> String {
        """
        You are a patient writing teacher. Explain the rule the user keeps breaking, briefly and kindly, \
        then write three practice sentences that each contain that mistake, and their corrected versions. \
        \(languageLine(context))
        """
    }
}
