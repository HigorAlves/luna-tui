import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// `@` file mentions, PandaCode's way (file-mentions.ts): the trigger, the
/// ranking, the quoting. The agent reads the file; nothing is attached.
struct FileMentionsTests {
    @Test func theTriggerIsAWordOfItsOwn() {
        #expect(FileMentions.query(in: "@Idle") == "Idle")
        #expect(FileMentions.query(in: "fix (@Idle") == "Idle")
        #expect(FileMentions.query(in: "fix @") == "")
        #expect(FileMentions.query(in: "mail me@host.com") == nil, "an email address is not a mention")
        #expect(FileMentions.query(in: "@a b") == nil, "a space ends it")
        #expect(FileMentions.query(in: "line one\n@two") == "two")
    }

    @Test func theNameRanksBeforeThePath() {
        let files = ["apple/LunaTests/IdleCostTests.swift", "apple/Luna/IdleCost.swift", "docs/idle.md", "idle/notes.txt", "README.md"]
        let ranked = FileMentions.rank(files, query: "idlecost.swift")
        #expect(ranked.first == "apple/Luna/IdleCost.swift", "the exact name first")
        #expect(FileMentions.rank(files, query: "idle").prefix(3) == ["docs/idle.md", "apple/Luna/IdleCost.swift", "apple/LunaTests/IdleCostTests.swift"],
                "then names that start with it, then names with it inside, then paths")
        #expect(FileMentions.rank(files, query: "").count == 5)
        #expect(FileMentions.rank(Array(repeating: "a.swift", count: 100), query: "a").count == FileMentions.limit)
    }

    @Test func foldersAreOfferedTooWithASlash() {
        #expect(FileMentions.withFolders(["a/b/c.swift", "a/d.swift"]) == ["a/", "a/b/", "a/b/c.swift", "a/d.swift"])
    }

    @Test func aPathWithSpacesIsQuoted() {
        #expect(FileMentions.inserted("docs/a.md") == "docs/a.md")
        #expect(FileMentions.inserted("docs/a b.md") == #""docs/a b.md""#)
    }

    @Test func gitListsTrackedAndUntrackedButNotIgnored() {
        #expect(FileMentions.listArgs(URL(fileURLWithPath: "/w")) == ["-C", "/w", "ls-files", "-co", "--exclude-standard"])
    }

    // MARK: - GitHub in @ (PandaCode's: inserted as #123, told on send)

    private let refs = [GitHubRef(number: 12, title: "Ring stops spinning", kind: .issue),
                        GitHubRef(number: 120, title: "Board: GitHub sync", kind: .pull),
                        GitHubRef(number: 7, title: "Steering for Codex", kind: .pull)]

    @Test func issuesAndPullRequestsAreReadFromGh() {
        let json = #"[{"number":12,"title":"Ring stops spinning","state":"OPEN"}]"#
        #expect(GitHubRef.list(fromJSON: json, kind: .issue) == [GitHubRef(number: 12, title: "Ring stops spinning", kind: .issue)])
        #expect(GitHubRef.listArgs(.pull) == ["pr", "list", "--state", "open", "--limit", "50", "--json", "number,title,state"])
    }

    @Test func aNumberFindsItsItemFirst() {
        #expect(GitHubRef.rank(refs, query: "12").map(\.number) == [12, 120])
        #expect(GitHubRef.rank(refs, query: "#7").map(\.number) == [7])
        #expect(GitHubRef.rank(refs, query: "board").map(\.number) == [120])
        #expect(GitHubRef.rank(refs, query: "").count == 3)
    }

    @Test func aPickBecomesItsNumber() {
        #expect(FileMentions.replacing(in: "fix @12", with: "#12") == "fix #12 ")
        #expect(FileMentions.replacing(in: "line\n(@ring", with: "#12") == "line\n(#12 ")
    }

    @Test func theMessageSaysWhatEachNumberIs() {
        let repo = URL(string: "https://github.com/HigorAlves/luna-notch")!
        let context = GitHubRef.context(for: "fix #12 and #7, not #99", refs: refs, repository: repo)
        #expect(context.contains("#12 is the issue \"Ring stops spinning\": https://github.com/HigorAlves/luna-notch/issues/12"))
        #expect(context.contains("#7 is the pull request \"Steering for Codex\": https://github.com/HigorAlves/luna-notch/pull/7"))
        #expect(!context.contains("#99"), "only what Luna knows")
        #expect(GitHubRef.context(for: "no numbers", refs: refs, repository: repo) == "")
    }
}
