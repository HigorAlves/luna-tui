import Testing
import Foundation

/// Teams stays when Luna's own Slack goes, so Teams' code, and the chat
/// code it stands on, names no type Slack's code declares: what Teams
/// shares with Slack is the Chat types (`Models/Chat`,
/// `Services/Integrations/Chat`, `InboxChat`), and Slack reaches Teams'
/// same-ask band only as a `ChatAskSource` (`InboxSlackAsks`).
struct ChatBoundaryTests {
    /// Slack's code: its two folders, and Slack's files elsewhere (its
    /// Inbox tab, views, settings pane and keys).
    private static func isSlack(_ f: LunaSources.File) -> Bool {
        f.path.contains("/Features/Integrations/Slack/")
            || f.name.hasPrefix("Slack") || f.name.hasPrefix("InboxSlack")
    }

    /// Teams' code: its two folders and Teams' files elsewhere, with the
    /// chat code both tools share.
    private static func isTeamsOrChat(_ f: LunaSources.File) -> Bool {
        f.path.contains("/Features/Integrations/Teams/") || f.path.contains("/Features/Integrations/Chat/")
            || f.name.hasPrefix("Teams") || f.name.hasPrefix("InboxTeams")
            || ["InboxChat.swift", "InboxChatParts.swift", "ChatSettingsParts.swift"].contains(f.name)
    }

    /// The types a file declares at its top level, by name.
    private static func declared(in f: LunaSources.File) -> [String] {
        let decl = /^(?:(?:public|internal|private|fileprivate|nonisolated|final|indirect|@MainActor|@Observable)\s+)*(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)/
        return f.code.compactMap { line in line.firstMatch(of: decl).map { String($0.1) } }
    }

    @Test func teamsAndTheSharedChatCodeNameNoSlackType() throws {
        let all = try LunaSources.all()
        let slack = all.filter(Self.isSlack)
        let teams = all.filter(Self.isTeamsOrChat)
        let forbidden = Set(slack.flatMap(Self.declared))

        // The scan sees what it is about: neither side is empty or misplaced.
        #expect(slack.contains { $0.path.hasSuffix("/Integrations/Slack/Logic/SlackItem.swift") })
        #expect(forbidden.isSuperset(of: ["SlackItem", "SlackItems", "SlackWords", "SlackInbox", "SlackSettings", "InboxSlack", "InboxSlackPane"]))
        for name in ["TeamsItem.swift", "TeamsInbox.swift", "InboxTeams.swift", "InboxTeamsView.swift", "TeamsSettingsPane.swift",
                     "ChatRules.swift", "ChatAsk.swift", "ChatSameAsk.swift", "InboxChat.swift", "ChatSettingsParts.swift"] {
            #expect(teams.contains { $0.name == name }, "\(name) is scanned")
        }
        #expect(!teams.contains { Self.isSlack($0) })

        let word = try Regex("\\b(" + forbidden.sorted().joined(separator: "|") + ")\\b")
        let trailingComment = try Regex(#"\s//(\s.*)?$"#)
        var found: [String] = []
        for f in teams {
            for (i, line) in f.code.enumerated() {
                let code = line.replacing(trailingComment, with: "")
                for m in code.matches(of: word) { found.append("\(f.name): \(code[m.range]) in “\(line.trimmingCharacters(in: .whitespaces))” (code line \(i + 1))") }
            }
        }
        #expect(found.isEmpty, "Teams names Slack's types:\n\(found.joined(separator: "\n"))")
    }

    /// Nothing is left under Slack's names that is the chat tools' own.
    @Test func noSlackNamedAliasForAChatType() throws {
        let aliases = try LunaSources.all().filter(Self.isSlack).flatMap { f in
            f.code.filter { $0.contains("typealias Slack") && $0.contains("= Chat") }.map { "\(f.name): \($0)" }
        }
        #expect(aliases.isEmpty, "\(aliases)")
    }
}
