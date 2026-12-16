import Foundation
import FoundationModels

/// One turn as Apple's runner hands it to a model: the instructions, the
/// prompt (the earlier turns as text and the new message), and the folder's
/// five tools.
struct AppleTurnRequest: Equatable, Sendable {
    let instructions: String
    let prompt: String
}

/// What runs a turn of Apple's runner: Apple's on-device model in the app,
/// a script in tests (which call the tools as the model would). Each element
/// is the reply so far, whole (FoundationModels' snapshots).
protocol AppleRunModel: Sendable {
    /// The model's context, in tokens.
    func contextTokens() async -> Int
    func respond(_ request: AppleTurnRequest, tools: AppleFileTools) -> AsyncThrowingStream<String, Error>
}

enum AppleRunError: LocalizedError, Equatable {
    case noModelInTests
    case unavailable(AppleUnavailable)
    case outgrewContext
    case refused

    var errorDescription: String? {
        switch self {
        case .noModelInTests: "Apple's model is never called in the test host."
        case .unavailable(.deviceNotEligible): "Apple Intelligence isn't available on this Mac."
        case .unavailable(.appleIntelligenceNotEnabled): "Apple Intelligence is turned off. Turn it on in System Settings, then try again."
        case .unavailable(.modelNotReady): "Apple's model is still getting ready. Try again in a few minutes."
        case .outgrewContext: "This turn outgrew Apple's model: it read more than the model can hold. Ask for a smaller step, or run the ticket on Claude Code or Codex."
        case .refused: "Apple's model declined this request."
        }
    }
}

/// Apple's on-device model (`SystemLanguageModel.default`): one
/// `LanguageModelSession` per turn, with the five tools. Never in the test host.
struct FoundationRunModel: AppleRunModel {
    func contextTokens() async -> Int {
        if #available(macOS 26.4, *) { return SystemLanguageModel.default.contextSize }
        return AppleChatEngine.onDeviceTokens
    }

    func respond(_ request: AppleTurnRequest, tools: AppleFileTools) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard !HookServer.isTestHost else { return continuation.finish(throwing: AppleRunError.noModelInTests) }
                if case .unavailable(let why) = AppleAvailability(SystemLanguageModel.default.availability) {
                    return continuation.finish(throwing: AppleRunError.unavailable(why))
                }
                let session = LanguageModelSession(model: .default, tools: AppleFileToolSet.tools(tools), instructions: request.instructions)
                do {
                    for try await snapshot in session.streamResponse(to: request.prompt) {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated static func mapped(_ error: Error) -> Error {
        if let generation = error as? LanguageModelSession.GenerationError {
            switch generation {
            case .exceededContextWindowSize: return AppleRunError.outgrewContext
            case .guardrailViolation, .refusal: return AppleRunError.refused
            default: break
            }
        }
        if #available(macOS 27, *), let model = error as? LanguageModelError {
            if case .contextSizeExceeded = model { return AppleRunError.outgrewContext }
            if case .guardrailViolation = model { return AppleRunError.refused }
            if case .refusal = model { return AppleRunError.refused }
        }
        return error
    }
}

/// The five tools as FoundationModels takes them: thin adapters, each one
/// call to `AppleFileTools`, which decides everything. Five is the most
/// TN3193 advises for a session on device.
enum AppleFileToolSet {
    static func tools(_ tools: AppleFileTools) -> [any Tool] {
        [ListFilesTool(tools: tools), ReadFileTool(tools: tools), SearchFilesTool(tools: tools),
         EditFileTool(tools: tools), WriteFileTool(tools: tools)]
    }

    static let names = ["listFiles", "readFile", "searchFiles", "editFile", "writeFile"]

    struct ListFilesTool: Tool {
        let name = "listFiles"
        let description = "Lists the files and folders in one folder of the project. Folders end with /."
        @Generable
        struct Arguments {
            @Guide(description: "A folder relative to the project, or . for the project itself.")
            var path: String
        }
        let tools: AppleFileTools
        func call(arguments: Arguments) async throws -> String { await tools.call(.list(path: arguments.path)) }
    }

    struct ReadFileTool: Tool {
        let name = "readFile"
        let description = "Reads a text file of the project, with line numbers. A long file is cut: read on from the line it says."
        @Generable
        struct Arguments {
            @Guide(description: "The file's path relative to the project.")
            var path: String
            @Guide(description: "The first line to read; leave out to start at the top.")
            var startLine: Int?
            @Guide(description: "The last line to read; leave out to read to the end.")
            var endLine: Int?
        }
        let tools: AppleFileTools
        func call(arguments: Arguments) async throws -> String {
            await tools.call(.read(path: arguments.path, startLine: arguments.startLine, endLine: arguments.endLine))
        }
    }

    struct SearchFilesTool: Tool {
        let name = "searchFiles"
        let description = "Finds a word or phrase in the project's files and names. Returns path:line: text for each match."
        @Generable
        struct Arguments {
            @Guide(description: "The exact text to look for, case-insensitive.")
            var query: String
        }
        let tools: AppleFileTools
        func call(arguments: Arguments) async throws -> String { await tools.call(.search(query: arguments.query)) }
    }

    struct EditFileTool: Tool {
        let name = "editFile"
        let description = "Changes one part of a file: replaces text found exactly once with new text. The user may be asked first."
        @Generable
        struct Arguments {
            @Guide(description: "The file's path relative to the project.")
            var path: String
            @Guide(description: "The exact text to replace, copied from the file, found once.")
            var find: String
            @Guide(description: "The text to put in its place.")
            var replace: String
        }
        let tools: AppleFileTools
        func call(arguments: Arguments) async throws -> String {
            await tools.call(.edit(path: arguments.path, find: arguments.find, replace: arguments.replace))
        }
    }

    struct WriteFileTool: Tool {
        let name = "writeFile"
        let description = "Creates a file, or replaces a short file whole. Prefer editFile for a change. The user may be asked first."
        @Generable
        struct Arguments {
            @Guide(description: "The file's path relative to the project.")
            var path: String
            @Guide(description: "The whole text of the file.")
            var contents: String
        }
        let tools: AppleFileTools
        func call(arguments: Arguments) async throws -> String {
            await tools.call(.write(path: arguments.path, contents: arguments.contents))
        }
    }
}
