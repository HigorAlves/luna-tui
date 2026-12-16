import SwiftUI
import LunaDesign
import AppKit

/// The picked pull request beside the list, 400 pt as the study draws it:
/// its repository and number, title, author and branches; then the
/// machine's cards, for its checks, its review, its merge state in
/// GitHub's words and the board ticket it is; "Hand to the Harness" with each
/// action greyed with why; Merge at the foot.
struct GitInspector: View {
    let pull: GitPull
    let now: Date
    let onRun: (GitAction) -> Void
    var onOpenTicket: (UUID) -> Void = { _ in }
    /// The board ticket, read once as the pick changes: the board is not
    /// watched from here.
    @State private var ticketCard: GitTicketCard?
    @Environment(GitDesk.self) private var desk
    @Environment(BoardStore.self) private var board
    @Environment(GitStore.self) private var git
    @Environment(BoardNavigator.self) private var nav

    static let width: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    #if !APPSTORE
                    GitMachineCard(pull: pull).id(pull.id)
                    #endif
                    checks
                    review
                    merge
                    ticket
                    checkoutCard
                    Text("Hand to the Harness").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 2).padding(.top, 6)
                    VStack(spacing: 1) {
                        let agents = GitInbox.agentActions(pull, directBuild: GitStore.directBuild)
                        ForEach(agents, id: \.self) { a in
                            GitActionRow(pull: pull, action: a, lifted: a == agents.first && GitInbox.blocker(pull, a, directBuild: GitStore.directBuild) == nil,
                                         onRun: { run(a) })
                        }
                    }
                    .padding(4)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                    #if !APPSTORE
                    GitPullDetailSection(pull: pull).id(pull.id)
                    #endif
                }
            }
            .scrollIndicators(.never)
            ForEach(["merge", "close", "clone"], id: \.self) { part in GitSheetFailure(text: desk.failure(.init(pull.id, part))) }
            mergeButton
        }
        .padding(.horizontal, 14).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: pull.id) { ticketCard = GitStore.ticketCard(for: pull.pr, in: board.board) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                GitRepoDot(hex: GitInbox.colorHex(pull.pr.repository, projects: board.board.projects))
                Text(pull.repoName)
                Text(verbatim: "#\(pull.pr.number)").font(.system(size: 11.5, design: .monospaced))
                Spacer(minLength: 4)
                Button { onRun(.openOnGitHub) } label: {
                    HStack(spacing: 3) {
                        Text("Open on GitHub")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(SettingsTheme.accent)
                }
                .buttonStyle(.plain)
                .help(pull.pr.url.absoluteString)
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            Text(pull.pr.title).font(.system(size: 15, weight: .semibold)).lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                GitAvatar(login: pull.pr.author, mine: pull.mine)
                Text(pull.pr.author + " ·")
                if !pull.pr.branch.isEmpty {
                    Text(pull.pr.branch).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
                if !pull.pr.base.isEmpty {
                    Image(systemName: "arrow.right").font(.system(size: 9))
                    Text(pull.pr.base).font(.system(size: 11.5, design: .monospaced)).lineLimit(1)
                }
                Text("· " + GitInbox.age(GitInbox.waitingSince(pull), now: now))
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            GitReadAs(pull: pull).id(pull.id)
        }
    }

    /// The window's, but for what sends: the list's own question asks it.
    /// Where the Harness has the repository: its folder, Show in Finder and New session here (this Mac's Harness only:
    /// a session's composer in that folder, nothing sent); none, Clone, asked first as C asks.
    @ViewBuilder private var checkoutCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Checkout").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            switch GitInbox.checkout(pull, harnessOnThisMac: git.harnessOnThisMac) {
            case .at(let folder, let opens):
                Label { Text(GitInbox.shortPath(folder, home: NSHomeDirectory())).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
                    icon: { Image(systemName: "folder").foregroundStyle(.secondary) }
                if opens {
                    HStack(spacing: 8) {
                        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        Button("New session here", systemImage: "bubble.left.and.text.bubble.right") { nav.compose("", in: folder) }
                            .help("A new session in this folder: its composer, nothing sent")
                    }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                } else {
                    Text("On the Harness's host, not this Mac.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            case .cloning:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("The Harness is cloning \(pull.pr.repository)…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            case .none:
                Text("No checkout on the Harness: it clones \(pull.repoName) beside its other repositories.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let off = desk.cloneOff(pull)
                Button("Clone", systemImage: "arrow.down.circle") { desk.askClone(pull) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                    .disabled(off != nil)
                    .help(off.map { "Off: \($0)" } ?? "Asks first; the Harness clones it (C)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func run(_ action: GitAction) {
        if action == .merge || action == .close { desk.ask(action, pull) } else { onRun(action) }
    }

    private var checks: some View {
        let card = GitInbox.checksCard(pull.checks)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                GitCheckGlyph(state: pull.checks.state)
                Text(card.title).font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)
                if let tally = card.tally { Text(tally).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
            if !pull.checks.all.isEmpty {
                WrapLayout(spacing: 12) {
                    ForEach(Array(pull.checks.all.enumerated()), id: \.offset) { _, c in
                        Button { if let url = c.url { NSWorkspace.shared.open(url) } } label: {
                            HStack(spacing: 3) {
                                Image(systemName: c.verdict == .passed ? "checkmark" : c.verdict == .failed ? "xmark" : "circle.dashed")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text(c.name).lineLimit(1)
                            }
                            .foregroundStyle(c.verdict == .failed ? InspectorInk.removed : c.verdict == .pending ? InspectorInk.working : GitInk.strong)
                        }
                        .buttonStyle(.plain)
                        .help(c.url == nil ? c.state : "\(c.state): open its log")
                    }
                }
                .font(.system(size: 11))
                .padding(.leading, 24)
            }
            #if !APPSTORE
            GitRerunRow(pull: pull).padding(.leading, 24)
            #endif
        }
        .inspectorCard()
    }

    private var review: some View {
        let card = GitInbox.reviewCard(pull)
        let asked = pull.reviewRequested && !pull.mine
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: asked ? "eye" : "text.bubble").font(.system(size: 12.5))
                    .foregroundStyle(asked || pull.pr.review == .changesRequested ? InspectorInk.approval
                                     : pull.pr.review == .approved ? InspectorInk.added : Color.secondary)
                    .frame(width: 14)
                Text(card.title).font(.system(size: 12.5, weight: .semibold))
            }
            Text(card.detail).font(.system(size: 11.5)).foregroundStyle(GitInk.strong).padding(.leading, 22)
        }
        .inspectorCard()
    }

    private var merge: some View {
        let card = GitInbox.mergeCard(pull)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.pull").font(.system(size: 12.5)).foregroundStyle(.secondary).frame(width: 14)
                Text(card.title).font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)
                if card.githubSays { Text("GitHub says").font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
            Text(card.detail).font(.system(size: 11.5)).foregroundStyle(GitInk.strong).padding(.leading, 22)
                .fixedSize(horizontal: false, vertical: true)
        }
        .inspectorCard()
    }

    /// The board ticket this pull request is: a click opens it on the board.
    @ViewBuilder private var ticket: some View {
        if let t = ticketCard {
            Button { onOpenTicket(t.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.split.3x1").font(.system(size: 12.5)).foregroundStyle(SettingsTheme.accent)
                    Text("\(t.label) · \(Text(t.stage).bold())")
                        .font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Open ticket").font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .inspectorCard(padding: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .help("The board's ticket for this pull request: \(t.title)")
        }
    }

    private var mergeButton: some View {
        let why = GitInbox.blocker(pull, .merge, directBuild: GitStore.directBuild)
        let merging = desk.isWorking(.init(pull.id, "merge"))
        return Button { if why == nil, !merging { run(.merge) } } label: {
            HStack(spacing: 6) {
                Text(why != nil ? "Merge · blocked" : merging ? "Merging…" : "Merge…")
                if why == nil { InspectorKeycap(keys: PullKeys.keycap(.merge), onAccent: true) }
            }
        }
        .buttonStyle(InspectorButtonStyle(tone: why == nil ? .primary : .grey, height: 30, fullWidth: true,
                                          ink: why == nil ? nil : GitInk.faint))
        .help(why.map { "Off: " + $0 } ?? "Merge with the repository's method; asks first")
    }
}
