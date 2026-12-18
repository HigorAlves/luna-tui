import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Git and Settings → Integrations → GitHub while the Luna machine reads GitHub with several accounts, light and
/// dark, to compare with GitWindow, GitParts and GitHubSettings. Nothing is asked of a network. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachineGitHubSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineGitHubSnapshot {
    private let machine = FakeMachine()
    private let fake = FakeHost()

    private static let readers = [MachineReader(id: "c1", login: "HigorAlves", error: nil, readAt: Date() - 40, pulls: 3, reviews: 1),
                                  MachineReader(id: "c2", login: "higor-acme", error: "GitHub refused the token (401)", readAt: Date() - 7200, pulls: 2, reviews: 1)]

    /// GitSnapshot's inbox as the machine reads it: luna and orc as the work account's, orc with none chosen.
    private static var snapshot: GitHubSnapshot {
        func read(_ pr: GitHubPullRequest) -> GitHubPullRequest {
            var pr = pr
            let mine = pr.author == GitSnapshot.me
            let pull = GitPull(pr: pr, mine: mine, reviewRequested: !mine, checks: GitChecks.of(pr), checkout: URL(fileURLWithPath: "/r"))
            var facts = MachinePullFacts(split: GitInbox.split(pull))
            for action in GitAction.menu { facts.blockers[action] = refusal(pull, action) }
            facts.account = pr.repository.hasSuffix("luna") || pr.repository.hasSuffix("pandacode") ? .id("c2") : pr.repository.hasSuffix("orc") ? .notChosen : .id("c1")
            facts.mine = mine
            facts.head = "abc"
            facts.checkout = pr.repository.hasSuffix("orc") ? nil : URL(fileURLWithPath: "/r")
            pr.machine = facts
            return pr
        }
        let s = GitSnapshot.snapshot
        return GitHubSnapshot(login: s.login, myPullRequests: s.myPullRequests.map(read), myPullRequestCount: s.myPullRequestCount,
                              reviewRequests: s.reviewRequests.map(read), reviewRequestCount: s.reviewRequestCount)
    }

    /// Why the machine would refuse an action on a pull request, in its words: what it decides, drawn as it answers.
    private static func refusal(_ pull: GitPull, _ action: GitAction) -> String? {
        switch action {
        case .openOnGitHub: nil
        case .merge: pull.split == .readyToMerge ? nil : "not ready to merge"
        case .close: pull.mine ? nil : "closing is for your own PRs"
        case .fixCI: pull.checks.state == .failure ? nil : "checks are green"
        case .review: pull.mine ? "review is for other people's PRs" : nil
        case .answerThreads: pull.mine ? (pull.pr.threadsMayBeOpen || pull.pr.review == .changesRequested ? nil : "no unresolved threads") : "threads are answered on your own PRs"
        }
    }

    private static let accounts = GitDesk.Accounts(readers: { readers }, writer: { pr in
        switch pr.machine?.account {
        case .id("c2"): .login("higor-acme")
        case .notChosen: .refused("no GitHub account is chosen for \(pr.repository): choose one in Settings → Integrations → GitHub")
        default: .login("HigorAlves")
        }
    }, account: { $0.hasSuffix("orc") ? nil : $0.hasSuffix("luna-notch") ? "c1" : "c2" })

    private func seed(pick: Int) async {
        let state = IslandState.shared, git = GitStore.shared
        state.githubSnapshot = Self.snapshot
        state.githubAllSnapshot = Self.snapshot
        state.githubUpdatedAt = Date() - 40
        state.githubError = nil
        git.view = .needsYou; git.query = ""; git.repository = nil; git.toggled = []
        git.selected = git.pulls.first { $0.pr.number == pick }?.id
        GitDesk.shared.accounts = Self.accounts
        let threads = #"[{"id":"T1","path":"crates/agent/src/hook_server.rs","line":457,"resolved":false,"outdated":false,"comments":[{"author":"jrocha","body":"Pausing on background tasks: what clears it if the tasks never report back?","at":"2026-11-30T10:00:00Z"},{"author":"HigorAlves","body":"The turn's end does. I'll add a test.","at":"2026-12-01T09:00:00Z"}]},{"id":"T2","path":"mod/register.js","line":88,"resolved":false,"outdated":true,"comments":[{"author":"jrocha","body":"Bump the mod's version, or Settings won't offer the update.","at":"2026-11-30T10:00:00Z"}]},{"id":"T3","path":null,"line":null,"resolved":true,"outdated":false,"comments":[{"author":"mkato","body":"Nice.","at":"2026-11-30T10:00:00Z"}]}]"#
        let files = #"[{"path":"crates/agent/src/hook_server.rs","additions":42,"deletions":7},{"path":"mod/register.js","additions":3,"deletions":3},{"path":"docs/HOOKS.md","additions":12,"deletions":0}]"#
        machine.answer("GET /github/prs/HigorAlves/luna-notch/\(pick)", 200, GitPullDetailsTests.detail(threads: threads, files: files))
        machine.answer("GET /github/prs/HigorAlves/orc/\(pick)", 409, #"{"error":"no_account","message":"no GitHub account is chosen for HigorAlves/orc: choose one for it or for HigorAlves"}"#)
        machine.answer("GET /github/prs/HigorAlves/luna-notch/\(pick)/files/patch", 200, #"{"path":"mod/register.js","previousPath":null,"patch":"@@ -84,7 +84,9 @@ export function register(app) {\n   app.on(\"Stop\", (e) => {\n-    if (e.background) return;\n+    // A background task that never reports back ends with the turn.\n+    if (e.background && !e.turnEnded) return;\n+    app.settle(e);\n   });\n }\n \n-export const VERSION = \"2.1.0\";\n+export const VERSION = \"2.1.1\";","truncated":false}"#)
        machine.settings(.github, rev: 3, enabled: true)
        let client = MachineClient(transport: machine, tokenPath: "/nowhere", token: { "t" })
        let details = GitPullDetails(client: { client })
        GitPullDetails.shared = details
        if let pull = git.pick {
            await details.read(pull)
            await details.readPatch("mod/register.js", of: pull)
        }
    }

    private func reset() {
        IslandState.shared.githubSnapshot = nil
        IslandState.shared.githubAllSnapshot = nil
        IslandState.shared.githubUpdatedAt = nil
        IslandState.shared.machineProblem = nil
        GitStore.shared.selected = nil
        GitStore.shared.view = .needsYou
        GitDesk.shared.accounts = .live(MachineConnection.shared)
        GitPullDetails.shared = GitPullDetails()
    }

    private func draw(_ view: some View, _ name: String, width: CGFloat, height: CGFloat? = nil) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.frame(width: width, height: height).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(origin: .zero, size: height.map { CGSize(width: width, height: $0) } ?? host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("github-\(name)-\(dark ? "dark" : "light").png"))
            window.contentView = nil
        }
    }

    private var window: some View {
        let git = GitStore.shared
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                WindowModeSwitch(modes: AgentsView.modes(gitBadge: git.needsYou), selection: .constant(AgentsView.Mode.git))
                    .padding(.horizontal, 10).padding(.top, 34).padding(.bottom, 8)
                GitSidebar()
            }
            .frame(width: 260).background(SidebarGround())
            GitListView(onRun: { _, _ in }).background(SettingsTheme.page)
            if let pick = git.pick {
                GitInspector(pull: pick, now: Date(), onRun: { _ in })
                    .frame(width: GitInspector.width).frame(maxHeight: .infinity).background(SettingsTheme.page)
                    .overlay(alignment: .leading) { Rectangle().fill(WindowChrome.hairline).frame(width: 1) }
            }
        }
    }

    @Test func theWindow() async throws {
        defer { reset() }
        await seed(pick: 29)
        try await draw(window, "window", width: 1440, height: 1500)
        try await draw(window, "window-narrow", width: 1100, height: 680)
        await seed(pick: 14)
        GitStore.shared.view = .account("c2")
        GitStore.shared.view = .split(.mine)
        GitStore.shared.selected = GitStore.shared.pulls.first { $0.pr.number == 14 }?.id
        try await draw(window, "no-account", width: 1440, height: 900)
        IslandState.shared.machineProblem = "The Luna machine isn't running at 127.0.0.1:4318."
        try await draw(window, "offline", width: 1440, height: 900)
    }

    /// Every prompt, as `KeyConfirm` draws it.
    @Test func thePrompts() async throws {
        defer { reset() }
        await seed(pick: 29)
        let git = GitStore.shared, desk = GitDesk.shared
        let ready = try #require(git.pulls.first { $0.pr.number == 27 }), threads = try #require(git.pulls.first { $0.pr.number == 29 })
        let red = try #require(git.pulls.first { $0.pr.number == 28 })
        let thread = try #require(GitPullDetails.shared.detail(threads)?.open.first)
        let review = ReviewDraft(event: .requestChanges, body: "The warm pool keeps the MCP host.", comments: [.init(path: "a.rs", line: 3, body: "x")], threadReplies: [])
        let still: @MainActor (GitPrompts.Target) -> Bool = { _ in true }
        let asked: [(String, KeyPrompt?)] = [
            ("merge", desk.prompt(.merge, ready)), ("close", desk.prompt(.close, threads)),
            ("clone", GitPrompts.clone(red, as: .login("HigorAlves"), stillValid: still) {}),
            ("comment", GitPrompts.comment("Looks right to me. One thing: the retry never resets its counter, so a second failure waits the longest.", on: threads, as: .login("HigorAlves"), stillValid: still) {}),
            ("reply-again", GitPrompts.reply("The turn's end does.", to: thread, on: threads, as: .login("HigorAlves"), again: true, stillValid: still) {}),
            ("resolve", GitPrompts.resolve(thread, on: threads, as: .login("HigorAlves"), stillValid: still) {}),
            ("rerun", GitPrompts.rerun(["lint"], on: red, as: .login("higor-acme"), stillValid: still) {}),
            ("review", KeyPrompt.destroy(GitMachineCard.TaskTarget(task: "t", gate: "g", name: "x"), question: GitMachineCard.confirmTitle(review, pull: threads), facts: GitMachineCard.confirmFacts(review),
                                         verb: "Post request changes", as: "higor-acme", tone: .plain, stillValid: { _ in true }) { _ in }),
        ]
        for (name, prompt) in asked {
            try await draw(KeyConfirm(desk: KeyDesk(), prompt: try #require(prompt)).padding(20), "prompt-\(name)", width: 400)
        }
        try await draw(GitCloneSheet(pull: try #require(git.pulls.first { $0.pr.number == 14 }), action: .review, onCloned: { _ in }, onCancel: {}), "clone-sheet", width: 340)
        let file = try #require(GitPullDetails.shared.detail(threads)?.files[1])
        try await draw(GitPatchSheet(pull: threads, file: file, onClose: {}), "patch", width: 760, height: 560)
    }

    /// The x menu, the ? sheet and the footer.
    @Test func theKeys() async throws {
        defer { reset() }
        await seed(pick: 28)
        let git = GitStore.shared
        let keys = KeyDesk(wait: { _ in }), router = KeyRouter()
        router.announce = { _ in }
        let source = KeySource([.surface(PullKeys.self, facts: {
            GitDesk.shared.facts(git.pick, filtered: false, refreshing: false, hasAll: true, hasRows: true)
        }, run: { _, _ in })], commands: .init(run: { _ in nil }, ask: { _ in .failure(PaletteProblem("no")) }))
        let token = keys.attach(to: router, source)
        try await draw(KeyFooter(desk: keys), "keys-footer", width: 780)
        _ = keys.take(KeyInput(KeyStroke("x")))
        try await draw(KeyOverlayCard(desk: keys).padding(20), "keys-menu", width: 460)
        keys.close()
        _ = keys.take(KeyInput(KeyStroke("?")))
        try await draw(KeyOverlayCard(desk: keys).padding(20), "keys-sheet", width: 600)
        keys.detach(token)
    }

    @Test func settings() async throws {
        defer { reset() }
        let readJSON = #"[{"id":"c1","error":null,"polledAt":"\#(Date().addingTimeInterval(-40).ISO8601Format())"},{"id":"c2","error":"GitHub refused the token (401)","polledAt":"\#(Date().addingTimeInterval(-7200).ISO8601Format())"}]"#
        func pr(_ n: Int, _ repo: String, _ account: String) -> String {
            #"{"repo":"\#(repo)","number":\#(n),"title":"PR","url":"https://github.com/\#(repo)/pull/\#(n)","author":"me","mine":true,"reviewRequested":false,"isDraft":false,"headRef":"f","baseRef":"main","fromFork":false,"reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"success","passed":1,"total":1,"failed":[],"all":[]},"unresolvedThreads":0,"split":"mine","localPath":null,"task":null,"updatedAt":"2026-11-27T10:00:00Z","account":\#(account)}"#
        }
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.answer("GET /github/prs", 200, #"{"prs":[\#([pr(1, "HigorAlves/luna-notch", #""c1""#), pr(2, "acme-corp/luna", #""c2""#), pr(3, "oss/orc", "null")].joined(separator: ","))],"polledAt":"2026-12-01T10:00:00Z","error":null,"accounts":\#(readJSON)}"#)
        machine.answer("GET /github/prs/all", 200, #"{"prs":[],"polledAt":"2026-12-01T10:00:00Z","error":null}"#)
        machine.answer("GET /github/accounts", 200, #"{"accounts":[{"id":"c1","host":"github.com","login":"HigorAlves","polledAt":null,"error":null},{"id":"c2","host":"github.com","login":"higor-acme","polledAt":null,"error":null}],"owners":{"github.com/acme-corp":"c2","github.com/higoralves":"c1"},"repos":{"github.com/higoralves/luna-notch":"c1"}}"#)
        machine.credentials(#"{"id":"c1","kind":"github","set":true,"last4":"9f2a","source":"store","host":"github.com","identity":{"id":"1","login":"HigorAlves"},"scopes":["repo"],"updatedAt":null,"problem":null}"#,
                            #"{"id":"c2","kind":"github","set":true,"last4":"77c1","source":"env","host":"github.com","identity":{"id":"2","login":"higor-acme"},"scopes":["repo"],"updatedAt":null,"problem":{"code":"unauthorized","message":"GitHub refused the token (401)"}}"#)
        let client = MachineClient(transport: machine, tokenPath: "/nowhere", token: { "t" })
        let c = MachineConnection(client: client, isTestHost: false, host: fake.host, running: { [$0.github] }, pause: { _ in await Task.yield() })
        c.configurationChanged()
        await eventually("live") { c.github.accounts != nil && c.github.status == .live }
        let desk = CredentialDesk(.github) { client }
        await desk.load()
        try await draw(MachineGitHubAccounts(flash: { _ in }, desk: desk, github: c.github).padding(28), "settings-on", width: 556)
        machine.answer("GET /settings/github", 200, #"{"area":"github","rev":4,"enabled":false,"values":{}}"#)
        machine.send("settings.changed", #"{"type":"settings.changed","area":"github","rev":4}"#)
        await eventually("off there") { c.github.served == false }
        try await draw(MachineGitHubAccounts(flash: { _ in }, desk: desk, github: c.github).padding(28), "settings-reads-off", width: 556)
        fake.on = false
        c.configurationChanged()
    }
}
