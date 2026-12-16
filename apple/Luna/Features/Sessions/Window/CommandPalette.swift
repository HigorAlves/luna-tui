import SwiftUI
import LunaDesign

/// The slash menu over the composer: what the session can run, filtered as
/// the user types, picked with the keyboard.
struct CommandPalette: View {
    let commands: [AgentCommand]
    let query: String
    var trigger: Character = "/"
    /// The rows come ranked (files): shown as given, not filtered again.
    var ranked = false
    @Binding var highlighted: Int
    let onPick: (AgentCommand) -> Void

    nonisolated static let maxRows = 12
    /// Rows shown before the list scrolls, and each row's height.
    nonisolated static let visibleRows = 10
    nonisolated static let rowHeight: CGFloat = 31

    /// The list's own height: an overlay is proposed the composer's, which
    /// left it three rows tall in the hero.
    nonisolated static func listHeight(rows: Int) -> CGFloat {
        CGFloat(min(max(rows, 1), visibleRows)) * (rowHeight + 1) + 12
    }

    /// The text after a `/` that starts the draft or its last line; nil when
    /// the palette should be closed (no slash, or a space after the name).
    nonisolated static func query(in draft: String, trigger: Character = "/") -> String? {
        guard let line = draft.split(separator: "\n", omittingEmptySubsequences: false).last else { return nil }
        // A slash opens the line; an @ can also follow a space mid-line.
        let start: Substring
        if line.hasPrefix(String(trigger)) { start = line }
        else if trigger != "/", let at = line.lastIndex(of: trigger), at == line.startIndex || line[line.index(before: at)] == " " { start = line[at...] }
        else { return nil }
        let rest = start.dropFirst()
        return rest.contains(" ") ? nil : String(rest)
    }

    /// Names starting with the query first, then names containing it; sorted; capped.
    nonisolated static func filter(_ commands: [AgentCommand], query: String) -> [AgentCommand] {
        let q = query.lowercased()
        let sorted = commands.sorted { $0.name < $1.name }
        guard !q.isEmpty else { return Array(sorted.prefix(maxRows)) }
        let prefix = sorted.filter { $0.name.lowercased().hasPrefix(q) }
        let inside = sorted.filter { !$0.name.lowercased().hasPrefix(q) && $0.name.lowercased().contains(q) }
        return Array((prefix + inside).prefix(maxRows))
    }

    /// The draft with its last line's `/query` replaced by `/name `.
    nonisolated static func insert(_ name: String, into draft: String, trigger: Character = "/") -> String {
        var lines = draft.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var last = lines[lines.count - 1]
        if let at = last.lastIndex(of: trigger) { last = String(last[..<at]) } else { last = "" }
        lines[lines.count - 1] = last + "\(trigger)\(name) "
        return lines.joined(separator: "\n")
    }

    /// The name with the typed part in the accent, the rest plain.
    nonisolated static func highlighted(_ name: String, query: String) -> (match: String, rest: String) {
        let q = query.lowercased()
        guard !q.isEmpty, name.lowercased().hasPrefix(q) else { return ("", name) }
        return (String(name.prefix(q.count)), String(name.dropFirst(q.count)))
    }

    /// The `@` list's name: files alone, with GitHub's issues and PRs, or
    /// with tickets, pull requests, issues and threads to mention.
    private var title: String {
        if commands.contains(where: { $0.mention != nil }) { return "Mention" }
        return commands.contains { $0.symbol == "smallcircle.filled.circle" || $0.symbol == "arrow.triangle.pull" } ? "Files and GitHub" : "Project files"
    }

    var body: some View {
        let rows = ranked ? commands : Self.filter(commands, query: query)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(trigger == "@" ? title : "Commands").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if !rows.isEmpty {
                    Text("\(rows.count)\(rows.count == Self.maxRows ? "+" : "")").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Label("move", systemImage: "arrow.up.arrow.down")
                    Label("pick", systemImage: "return")
                    Label("close", systemImage: "escape")
                }
                .font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, c in
                            let parts = Self.highlighted(c.name, query: query)
                            HStack(spacing: 10) {
                                Image(systemName: c.symbol ?? (trigger == "@" ? "doc" : c.isSkill ? "sparkles" : "command"))
                                    .font(.system(size: 11)).frame(width: 16)
                                    .foregroundStyle(i == highlighted ? SettingsTheme.accent : Color.secondary)
                                Text("\(Text(String(trigger)).foregroundStyle(.secondary))\(Text(parts.match).foregroundStyle(SettingsTheme.accent).fontWeight(.semibold))\(parts.rest)")
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .lineLimit(1)
                                if !c.description.isEmpty {
                                    Text(c.description).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if trigger == "/" {
                                    Text(c.isSkill ? "skill" : "command").font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.tertiary).textCase(.uppercase)
                                }
                            }
                            .padding(.horizontal, 10).frame(height: Self.rowHeight)
                            .background(i == highlighted ? SettingsTheme.accentWash : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                            .onTapGesture { onPick(c) }
                            .id(i)
                        }
                        if rows.isEmpty {
                            Text(commands.isEmpty ? (trigger == "@" ? "Looking through the project…" : "This session lists no commands yet") : "Nothing matches")
                                .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(12)
                        }
                    }
                    .padding(6)
                }
                .frame(height: Self.listHeight(rows: rows.count))
                .onChange(of: highlighted) { _, h in scroller.scrollTo(h) }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .onChange(of: rows.count) { _, n in highlighted = min(highlighted, max(0, n - 1)) }
    }
}
