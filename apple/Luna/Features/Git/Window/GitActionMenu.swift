import SwiftUI
import LunaDesign

/// A pull request's actions (right-click or ⌘K on a row), as the study draws
/// them: every action listed, the ones that can't run greyed with why, as
/// luna-tui does; Merge and Close set apart under a divider; each with its key.
/// The reasons are GitHub's as last read, and the foot says when that was.
struct GitActionMenu: View {
    let pull: GitPull
    /// When GitHub was last read; the foot's age is worked out as the menu draws.
    var readAt: Date? = nil
    let onRun: (GitAction) -> Void
    @State private var hovered: GitAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "\(pull.repoName) #\(pull.pr.number)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
            ForEach(GitAction.menu, id: \.self) { action in
                if action == .merge {
                    Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.horizontal, 14).padding(.vertical, 4)
                }
                GitActionRow(pull: pull, action: action, lifted: lifted == action, readAt: readAt, onRun: { onRun(action) })
                    .onHover { if $0 { hovered = action } else if hovered == action { hovered = nil } }
                    .padding(.horizontal, 6)
            }
            // No clock of its own: the age is as of the menu's opening.
            if let read = GitInbox.readLine(readAt, now: Date()) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .semibold))
                    Text(read)
                }
                .font(.system(size: 11)).foregroundStyle(GitInk.faint)
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 2)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 400)
    }

    /// The row under the pointer, else the first that can run: the study lifts it.
    private var lifted: GitAction? {
        hovered ?? GitAction.menu.first { $0 != .openOnGitHub && GitInbox.blocker(pull, $0, directBuild: GitStore.directBuild) == nil }
    }
}

/// An action as the actions menus draw it: its glyph, its title over what it
/// does or why it's off, its key at the end.
struct ActionRow: View {
    /// None where a menu's rows have none.
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    /// After the title's end, before the key: ":group".
    var note: String? = nil
    let keys: String
    var destructive = false
    var off = false
    var lifted = false

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12.5)).frame(width: 16)
                    .foregroundStyle(destructive ? InspectorInk.removed : lifted && !off ? SettingsTheme.accent : Color.primary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: lifted && !off ? .semibold : .regular))
                    .foregroundStyle(destructive && !off ? InspectorInk.removed : Color.primary)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(GitInk.faint).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let note { Text(verbatim: note).font(.system(size: 11, design: .monospaced)).foregroundStyle(GitInk.faint).lineLimit(1) }
            InspectorKeycap(keys: keys)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(lifted && !off ? SettingsTheme.accent.opacity(0.10) : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .opacity(off ? 0.55 : 1)
    }
}

/// One action of a pull request's. The inspector's "Hand to an agent" uses the same row.
struct GitActionRow: View {
    let pull: GitPull
    let action: GitAction
    var lifted = false
    /// When GitHub was last read: an action that is off says it with why.
    var readAt: Date? = nil
    let onRun: () -> Void

    var body: some View {
        let off = GitInbox.blocker(pull, action, directBuild: GitStore.directBuild) != nil
        let close = action == .close
        Button { if !off { onRun() } } label: {
            ActionRow(symbol: action.symbol, title: action.title, detail: GitInbox.line(pull, action, directBuild: GitStore.directBuild),
                      keys: PullKeys.keycap(action), destructive: close, off: off, lifted: lifted)
        }
        .buttonStyle(.plain)
        // Not `.disabled`: that would grey it twice. An action that is off does nothing.
        .accessibilityAddTraits(off ? [] : .isButton)
        .help(Self.help(pull, action, readAt: readAt, now: Date()))
    }

    /// The pointer's note: the title, or why it's off and how old GitHub's word is.
    nonisolated static func help(_ pull: GitPull, _ action: GitAction, readAt: Date?, now: Date) -> String {
        guard let why = GitInbox.blocker(pull, action, directBuild: GitStore.directBuild) else { return action.title }
        return "Off: " + why + (GitInbox.readLine(readAt, now: now).map { " (\($0))" } ?? "")
    }
}
