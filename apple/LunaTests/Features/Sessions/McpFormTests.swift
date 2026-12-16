import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// An MCP server asking the user for input, as Claude (control request
/// `elicitation`, 2.1.308) and Codex (`mcpServer/elicitation/request`,
/// 0.164.0) carry it: one form, answered in each agent's words.
struct McpFormTests {
    private let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "repo": ["type": "string", "title": "Repository", "minLength": 3],
            "count": ["type": "integer", "title": "How many", "minimum": 1, "maximum": 5, "default": 2],
            "private": ["type": "boolean", "title": "Private"],
            "colour": ["type": "string", "enum": ["red", "blue"], "enumNames": ["Red", "Blue"]],
            "labels": ["type": "array", "items": ["type": "string", "enum": ["bug", "agents"]]],
            "api_token": ["type": "string", "title": "Token"],
        ],
        "required": ["repo", "colour"],
    ]

    private func claude() throws -> McpForm {
        try #require(McpForm.claude(requestId: "r1", [
            "subtype": "elicitation", "mcp_server_name": "github", "message": "Where should the issue go?",
            "mode": "form", "requested_schema": schema,
            "property_order": ["repo", "colour", "count", "private", "labels", "api_token"]]))
    }

    @Test func claudesRequestIsReadInTheServersOrder() throws {
        let form = try claude()
        #expect(form.server == "github" && form.message == "Where should the issue go?")
        #expect(form.fields.map(\.key) == ["repo", "colour", "count", "private", "labels", "api_token"])
        #expect(form.fields.first { $0.key == "count" }?.kind == .number(integer: true, min: 1, max: 5))
        #expect(form.fields.first { $0.key == "colour" }?.kind == .choice(options: [.init(value: "red", title: "Red"), .init(value: "blue", title: "Blue")], multi: false))
        #expect(form.fields.first { $0.key == "labels" }?.kind == .choice(options: [.init(value: "bug", title: "bug"), .init(value: "agents", title: "agents")], multi: true))
        #expect(form.fields.first { $0.key == "api_token" }?.secret == true, "named like a token: masked")
        #expect(form.fields.first { $0.key == "repo" }?.required == true)
    }

    @Test func codexsRequestIsReadToo() throws {
        let form = try #require(McpForm.codex(requestId: 7, JSONValue.wrap([
            "threadId": "t", "serverName": "github", "mode": "form", "message": "Pick one", "requestedSchema": schema])))
        #expect(form.id == "7" && form.server == "github" && form.fields.count == 6)
        let link = try #require(McpForm.codex(requestId: 8, JSONValue.wrap([
            "threadId": "t", "serverName": "linear", "mode": "url", "message": "Sign in", "url": "https://linear.app/auth", "elicitationId": "e1"])))
        #expect(link.url?.host == "linear.app" && link.fields.isEmpty)
    }

    @Test func nothingGoesBackUntilItHolds() throws {
        let form = try claude()
        var values = form.defaults
        #expect(values["count"] == .number(2))
        #expect(form.problems(values)["repo"] != nil && form.problems(values)["colour"] != nil)
        values["repo"] = .text("ab")
        #expect(form.problems(values)["repo"] != nil, "shorter than minLength")
        values["repo"] = .text("HigorAlves/luna-notch")
        values["colour"] = .text("blue")
        values["count"] = .number(9)
        #expect(form.problems(values)["count"] != nil, "above the maximum")
        values["count"] = .number(3)
        #expect(form.problems(values).isEmpty)
        let content = form.content(values)
        #expect(content["repo"] as? String == "HigorAlves/luna-notch" && content["count"] as? Int == 3 && content["colour"] as? String == "blue")
    }

    @Test func eachAgentHearsTheAnswerInItsOwnWords() throws {
        let claudeReply = McpForm.claudeReply(requestId: "r1", .accept(["repo": "a/b"]))
        let body = (claudeReply.json["response"] as? [String: Any])?["response"] as? [String: Any]
        #expect(body?["action"] as? String == "accept" && (body?["content"] as? [String: Any])?["repo"] as? String == "a/b")
        #expect(((McpForm.claudeReply(requestId: "r1", .decline).json["response"] as? [String: Any])?["response"] as? [String: Any])?["action"] as? String == "decline")
        let codex = McpForm.codexReply(requestId: 7, .cancel)
        #expect(codex.contains(#""action":"cancel""#) && codex.contains(#""id":7"#))
    }

    @Test func claudesFormIsAStepNotARefusal() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let step = try p.receive(["type": "control_request", "request_id": "r1",
                                  "request": ["subtype": "elicitation", "mcp_server_name": "github", "message": "Which?", "requested_schema": schema]])
        #expect(step.writes.isEmpty && step.forms.count == 1)
    }

    @Test func codexsFormFromAnotherServerIsShownNotDeclined() {
        var s = CodexStream(threadId: "t")
        let step = s.receive(.request(id: 4, method: "mcpServer/elicitation/request", params: JSONValue.wrap(
            ["threadId": "t", "serverName": "github", "mode": "form", "message": "Token?", "requestedSchema": schema])))
        #expect(step.replies.isEmpty && step.forms.count == 1)
    }

    // MARK: - In the notch: a form the question card can carry

    @Test func aShortPlainFormGoesToTheNotchAsQuestions() throws {
        let form = try #require(McpForm.claude(requestId: "r2", [
            "mcp_server_name": "github", "message": "Where?",
            "requested_schema": ["type": "object", "required": ["repo", "colour"], "properties": [
                "repo": ["type": "string", "title": "Repository"],
                "colour": ["type": "string", "enum": ["red", "blue"], "enumNames": ["Red", "Blue"]],
                "private": ["type": "boolean", "title": "Private"]]]]))
        let questions = try #require(form.notchQuestions)
        #expect(questions.map { $0["question"] as? String } == ["colour", "Private", "Repository"])
        #expect((questions[0]["options"] as? [[String: Any]])?.compactMap { $0["label"] as? String } == ["Red", "Blue"])
        #expect((questions[1]["options"] as? [[String: Any]])?.compactMap { $0["label"] as? String } == ["Yes", "No"])
        let values = form.values(fromAnswers: ["Repository": "a/b", "colour": "Blue", "Private": "Yes"])
        #expect(values == ["repo": .text("a/b"), "colour": .text("blue"), "private": .flag(true)])
        #expect(form.problems(values).isEmpty)
    }

    @Test func secretsLinksAndLongFormsStayInTheWindow() throws {
        #expect(try claude().notchQuestions == nil, "a token field is never typed into the notch")
        let link = try #require(McpForm.codex(requestId: 9, JSONValue.wrap(["serverName": "x", "mode": "url", "url": "https://a.b", "message": "Sign in"])))
        #expect(link.notchQuestions == nil)
    }
}
