import Testing
import Foundation
import FoundationModels
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The chat keeps two tools, as TN3193 advises a session on device: Luna's
/// own status, and the window in front, read only when the user points at it.
@MainActor
struct ChatToolsTests {
    private let at9 = DateComponents(calendar: .current, year: 2026, month: 10, day: 17, hour: 9, minute: 22).date!

    @Test func theChatHasTwoTools() {
        let tools = AppleChatEngine.tools(status: { LunaStatus() }, pointed: { false }, read: { _ in .failure(.nothingToRead) })
        #expect(tools.map(\.name) == ["readWindow", "lunaStatus"])
        #expect(tools.allSatisfy { !$0.description.isEmpty })
    }

    /// Every session the engine builds has them: on device, on Private Cloud,
    /// and one carrying a transcript over.
    @Test func everySessionIsBuiltWithTheTools() throws {
        let source = try #require(LunaSources.all().first { $0.name == "AppleChatEngine.swift" })
        let sessions = source.code.filter { $0.contains("LanguageModelSession(model:") }
        #expect(sessions.count == 4)
        #expect(sessions.allSatisfy { $0.contains("tools: tools") })
        #expect(AppleChatEngine().sessionsMade == 0)
    }

    @Test func statusInWords() {
        var s = LunaStatus()
        s.waiting = [.init(project: "korus", asking: false), .init(project: "luna", asking: true)]
        #expect(s.text(.sessions, now: at9) == "korus is waiting for your approval. luna has a question.")
        #expect(LunaStatus().text(.everything, now: at9) == "Nothing waiting.")
        #expect(LunaStatus().text(.sessions, now: at9) == "Nothing waiting.")
        s.focusLeft = 12 * 60
        #expect(s.text(.focus, now: at9) == "Focus: 12 min left.")
        #expect(LunaStatus().text(.focus, now: at9) == "No focus running.")
    }

    @Test func theRestOfItInWords() {
        var s = LunaStatus()
        s.nextEvent = .init(title: "Standup", start: at9.addingTimeInterval(8 * 60), end: at9.addingTimeInterval(23 * 60))
        #expect(s.text(.calendar, now: at9) == "Next: Standup at 9:30 AM, in 8 minutes.")
        s.pullRequests = [.init(name: "luna#10", title: "Agents window", state: "checks failing")]
        #expect(s.text(.pullRequests, now: at9) == "luna#10 Agents window: checks failing.")
        s.deploys = [.init(project: "luna-site", status: "Error", at: at9.addingTimeInterval(-5 * 60))]
        #expect(s.text(.deploys, now: at9) == "luna-site: Error, 5m ago.")
        s.desks = [.init(slot: 1, name: "Writing"), .init(slot: 2, name: "Review")]
        #expect(s.text(.desks, now: at9) == "Desks: 1 Writing, 2 Review.")
        let all = s.text(.everything, now: at9)
        for part in ["Standup", "luna#10", "luna-site", "Writing"] { #expect(all.contains(part)) }
    }

    @Test func aPullRequestsStateInWords() {
        func pr(_ checks: GitHubPullRequest.Checks, _ review: GitHubPullRequest.Review = .none) -> GitHubPullRequest {
            var p = GitHubPullRequest(repository: "higor/luna", number: 10, title: "Agents window", url: URL(string: "https://github.com")!,
                                      author: "higor", branch: "b", isDraft: false, updatedAt: at9, checks: checks, review: review,
                                      hasConflicts: false)
            p.mergeable = .mergeable
            return p
        }
        #expect(LunaStatus.PullRequest(pr(.failing)) == .init(name: "luna#10", title: "Agents window", state: "checks failing"))
        #expect(LunaStatus.PullRequest(pr(.passing, .approved)).state == "ready to merge")
        #expect(LunaStatus.PullRequest(pr(.running)).state == "checks running")
        #expect(LunaStatus.PullRequest(pr(.passing, .changesRequested)).state == "changes requested")
    }

    @Test(arguments: ["summarize this page", "what does this say?", "fix the code here", "o que diz aqui?", "o que é isso?",
                      "explique esta página"])
    func pointing(_ q: String) { #expect(Deixis.pointsAtWindow(q)) }

    /// Only "this" and "here" point (CLAUDE.md): "that" is as often the
    /// chat's last reply, and "the page" or "the selection" alone could be any.
    @Test(arguments: ["what is a monad?", "write a haiku", "thistle soup recipe", "where is Herat?",
                      "is that right?", "explain that again", "the page numbers in my essay", "what's the selection process?"])
    func notPointing(_ q: String) { #expect(!Deixis.pointsAtWindow(q)) }

    @Test func theWindowIsReadOnlyWhenPointedAt() async throws {
        let reads = Box(0)
        let tool = ReadWindowTool(pointed: { false }, attached: { false }, read: { _ in reads.value += 1; return .failure(.nothingToRead) })
        let out = try await tool.call(arguments: .init(part: .whole))
        #expect(out == "The user hasn't pointed at a window.")
        #expect(reads.value == 0)
    }

    @Test func textAlreadyThereIsNotReadAgain() async throws {
        let reads = Box(0)
        let tool = ReadWindowTool(pointed: { true }, attached: { true }, read: { _ in reads.value += 1; return .failure(.nothingToRead) })
        #expect(try await tool.call(arguments: .init(part: .whole)) == ReadWindowTool.alreadyThere)
        #expect(reads.value == 0)
    }

    @Test func aRefusalIsSaidAsItsNote() async throws {
        let tool = ReadWindowTool(pointed: { true }, attached: { false }, read: { _ in .failure(.secureField) })
        #expect(try await tool.call(arguments: .init(part: .selection)) == "Luna doesn't read password fields.")
    }

    @Test func aReadIsHandedBackWithWhatItIs() async throws {
        let parts = Box<[ReadWindowTool.Part]>([])
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Monads are burritos.")
        let tool = ReadWindowTool(pointed: { true }, attached: { false }, read: { parts.value.append($0); return .success(text) })
        let out = try await tool.call(arguments: .init(part: .whole))
        #expect(out.contains("Page text from Safari") && out.contains("Monads are burritos."))
        #expect(parts.value == [.whole])
    }

    private let safari = PromptTarget(app: .init(name: "Safari", pid: 1, bundleId: "com.apple.Safari"))

    /// The tool's read puts what it read on the chip, with the window it read.
    @Test(.tags(.ui)) func aReadShowsOnTheChip() async {
        let state = IslandState.shared
        let saved = (state.promptContext, state.promptTarget)
        defer { (state.promptContext, state.promptTarget) = saved }
        state.promptContext = nil
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Hello there.")
        let read = PromptContext.window(appName: "Safari", title: "Luna", url: nil, text: text)
        let result = await ReadWindowTool.reading(.whole, from: safari, into: state) { _, _ in (read, .success(text)) }
        #expect(result == .success(text))
        #expect(state.promptContext == read && state.promptTarget == safari)

        state.promptContext = nil
        let none = await ReadWindowTool.reading(.whole, from: nil, into: state) { _, _ in (read, .success(text)) }
        #expect(none == .failure(.nothingToRead), "no app was in front")
        #expect(state.promptContext == nil)
    }

    /// A dropped file is what "this" is: the window is not read, and the
    /// file stays — whatever the tool or Claude's path asks.
    @Test(.tags(.ui)) func aReadNeverReplacesAFile() async {
        let state = IslandState.shared
        let saved = (state.promptContext, state.promptTarget)
        defer { (state.promptContext, state.promptTarget) = saved }
        let file = PromptContext.file(name: "notes.txt", fileURL: nil)
        state.promptContext = file
        let reads = Box(0)
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Front window.")
        let result = await ReadWindowTool.reading(.whole, from: safari, into: state) { _, _ in
            reads.value += 1
            return (.window(appName: "Safari", title: "Luna", url: nil, text: text), .success(text))
        }
        #expect(result == .failure(.nothingToRead) && reads.value == 0)
        #expect(state.promptContext == file)
        #expect(ReadWindowTool.target(in: state) == nil, "nothing for \"this\" to read over a file")
    }

    /// The chat changed while the app answered — a file dropped, the chip's
    /// × — and that is kept: the read does not land over it.
    @Test(.tags(.ui)) func aReadLandsOnlyOnTheChatItWasFor() async {
        let state = IslandState.shared
        let saved = (state.promptContext, state.promptTarget)
        defer { (state.promptContext, state.promptTarget) = saved }
        state.promptContext = .window(appName: "Safari", title: "Luna", url: nil)
        state.promptTarget = safari
        let file = PromptContext.file(name: "contract.pdf", fileURL: nil)
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Page.")
        _ = await ReadWindowTool.reading(.whole, from: safari, into: state) { _, _ in
            state.promptContext = file
            return (.window(appName: "Safari", title: "Luna", url: nil, text: text), .success(text))
        }
        #expect(state.promptContext == file)
    }

    /// "explain this selection" reads the selection alone, never the whole
    /// window for it.
    @Test(arguments: [("explain this selection", ReadWindowTool.Part.selection), ("fix the selected code here", .selection),
                      ("summarize this page", .whole), ("what does this say?", .whole)])
    func whatOfTheWindowIsRead(_ q: String, _ part: ReadWindowTool.Part) {
        #expect(Deixis.part(for: q) == part)
    }

    @Test func theStatusToolSaysTheTopicAsked() async throws {
        var s = LunaStatus()
        s.focusLeft = 5 * 60
        let tool = LunaStatusTool(read: { s })
        #expect(try await tool.call(arguments: .init(topic: .focus)) == "Focus: 5 min left.")
    }

    @Test func noToolActs() throws {
        for name in ["ChatTools.swift", "LunaStatus.swift"] {
            let file = try #require(LunaSources.all().first { $0.name == name })
            #expect(!file.contains("ActionRunner"), "\(name) reaches the runner")
        }
    }
}
