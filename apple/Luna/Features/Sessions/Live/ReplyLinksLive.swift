import AppKit
import LunaDesign

/// A reply's links at work (Labs: Session tools, `ReplyLinks`): found once
/// per finished reply and kept with it, never per redraw or for a reply
/// still streaming; each opens only from the user's click.
@MainActor
final class ReplyLinkCache {
    static let shared = ReplyLinkCache(limit: 2 * ConversationReader.maxMessages)

    private let limit: Int
    /// Each reply's runs with their links, by its text and folder; empty when it has none.
    private var linked: [String: [String: AttributedString]] = [:]
    private var order: [String] = []
    private(set) var findCount = 0

    init(limit: Int) { self.limit = max(1, limit) }

    /// The document's runs with their links, worked out on the first ask.
    func runs(of document: MarkdownDocument, text: String, folder: URL) -> [String: AttributedString] {
        let key = folder.path + "\u{0}" + text
        if let hit = linked[key] { return hit }
        findCount += 1
        let found = ReplyLinks.find(in: text, folder: folder.path, exists: { FileManager.default.fileExists(atPath: $0) },
                                    pulls: ReplyLinksLive.pulls(in: folder), keyPrefixes: ReplyLinksLive.keyPrefixes())
        var runs: [String: AttributedString] = [:]
        if !found.isEmpty {
            for run in document.runTexts {
                let words = found.filter { run.contains($0.text) }
                if !words.isEmpty { runs[run] = ReplyLinks.linked(document.inline(run), found: words) }
            }
        }
        linked[key] = runs
        order.append(key)
        if order.count > limit { linked[order.removeFirst()] = nil }
        return runs
    }
}

/// Where a click on a reply's link goes: the editor at the line, the pull
/// request in Git, the ticket on the board, the issue in Jira.
@MainActor
enum ReplyLinksLive {
    nonisolated static let editorKey = "agents.openFilesIn"

    static var editor: ReplyLinks.Editor { ReplyLinks.Editor.saved(SessionsSettings.live?.string(forKey: editorKey)) }

    /// The poll's open pull requests in the folder's repository, by number.
    static func pulls(in folder: URL, island: IslandState = .shared) -> Set<Int> {
        guard let snapshot = island.githubSnapshot, let repo = GitHubRepoRef.origin(of: folder) else { return [] }
        return Set(GitInbox.pulls(snapshot).filter { GitHubRepoRef.of($0.pr) == repo }.map(\.pr.number))
    }

    /// The board's projects' keys, and the Jira projects set up while Jira can be called.
    static func keyPrefixes(board: BoardStore = .shared, jira: JiraStore = .shared) -> Set<String> {
        var keys = Set(board.board.projects.map(\.prefix))
        if jira.canRead { keys.formUnion(jira.projectKeys) }
        return keys
    }

    /// Opens a reply's link; false for any other URL, which goes its own way.
    static func open(_ url: URL, folder: URL, island: IslandState = .shared, boards: BoardStore = .shared,
                     jira: JiraStore = .shared, navigator: BoardNavigator = .shared) -> Bool {
        guard let target = ReplyLinks.target(from: url) else { return false }
        switch target {
        case .file(let path, let line, let column):
            openFile(path, line: line, column: column)
        case .pull(let n):
            guard let snapshot = island.githubSnapshot, let repo = GitHubRepoRef.origin(of: folder),
                  let pull = GitInbox.pulls(snapshot).first(where: { $0.pr.number == n && GitHubRepoRef.of($0.pr) == repo })
            else { return true }
            navigator.open(pullRequest: pull.pr.url)
        case .key(let key):
            let board = boards.board
            if let task = board.tasks.first(where: { board.displayId(of: $0) == key }) {
                navigator.show(task: task.id)
            } else if jira.canRead {
                navigator.showJira(issue: key)
            }
        }
        return true
    }

    private static func openFile(_ path: String, line: Int, column: Int?) {
        let file = URL(fileURLWithPath: path)
        // Checked again on the click: it may have gone since the reply came.
        guard FileManager.default.fileExists(atPath: path) else { NSSound.beep(); return }
        let editor = editor
        #if !APPSTORE
        if editor == .xcode {
            let p = Process()
            p.environment = MachineTokens.withoutToken(ProcessInfo.processInfo.environment)
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xed")
            p.arguments = ReplyLinks.xedArguments(path: path, line: line)
            if (try? p.run()) != nil { return }
        }
        #endif
        if let url = ReplyLinks.editorURL(editor, path: path, line: line, column: column), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(file)
    }
}
