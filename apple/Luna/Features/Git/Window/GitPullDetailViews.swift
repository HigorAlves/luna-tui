#if !APPSTORE
import SwiftUI
import LunaDesign
import BuddyEngine

/// The inspector's threads, files and comment box while the Luna machine reads GitHub: read when the
/// pull request is picked; a reply, a resolve and a comment each ask first and name who they go as.
struct GitPullDetailSection: View {
    let pull: GitPull
    @Environment(GitPullDetails.self) private var details
    @Environment(GitDesk.self) private var desk
    @State private var showSettled = false
    @State private var replying: String?
    /// The file whose change is open.
    @State private var opened: OpenFile?

    struct OpenFile: Identifiable { let file: GitPullDetails.File; var id: String { file.path } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let detail = details.detail(pull) {
                if !detail.threads.isEmpty { threads(detail) }
                if !detail.files.isEmpty { files(detail) }
            } else if details.isReading(pull) {
                line("Reading its threads and files…")
            }
            if let problem = details.problem(pull) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    GitSheetFailure(text: problem)
                    Spacer(minLength: 4)
                    Button("Read again") { Task { await details.read(pull, again: true) } }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
                .inspectorCard()
            }
            GitSayBox(pull: pull, part: .comment, prompt: "Comment on the pull request", verb: "Comment…")
                .inspectorCard()
        }
        .task(id: "\(pull.id) \(pull.pr.updatedAt.timeIntervalSince1970) \(pull.pr.machine?.head ?? "")") { await details.read(pull) }
        .sheet(item: $opened) { GitPatchSheet(pull: pull, file: $0.file, onClose: { opened = nil }) }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 2)
    }

    // MARK: Threads

    private func threads(_ detail: GitPullDetails.Detail) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble").font(.system(size: 12.5)).foregroundStyle(detail.open.isEmpty ? Color.secondary : InspectorInk.approval).frame(width: 14)
                Text("Threads").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)
                Text(GitThreadWords.tally(open: detail.open.count, settled: detail.settled.count)).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            ForEach(detail.open) { thread($0, settled: false) }
            if !detail.settled.isEmpty {
                Button(showSettled ? "Hide the resolved ones" : "Show the resolved ones") { showSettled.toggle() }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                if showSettled { ForEach(detail.settled) { thread($0, settled: true) } }
            }
        }
        .inspectorCard()
    }

    private func thread(_ t: GitThread, settled: Bool) -> some View {
        let resolve = GitPullDetails.Part.resolve(t.id)
        let resolving = desk.isWorking(.init(pull.id, resolve.name))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(t.place).font(.system(size: 11, design: .monospaced)).foregroundStyle(SettingsTheme.accent).lineLimit(1).truncationMode(.middle)
                    .help(t.path ?? t.place)
                if t.outdated { GitTag(text: "Outdated", hex: nil) }
                Spacer(minLength: 0)
            }
            ForEach(Array(t.comments.enumerated()), id: \.offset) { _, c in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        GitAvatar(login: c.author, size: 14)
                        Text(c.author + (c.at.map { " · " + GitInbox.age($0, now: Date()) } ?? "")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(c.body).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if !settled {
                if replying == t.id {
                    GitSayBox(pull: pull, part: .reply(t.id), prompt: "Reply on this thread", verb: "Reply…", onCancel: { replying = nil })
                } else {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        Button(resolving ? "Resolving…" : "Resolve…") { ask(resolve) }
                            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)).disabled(resolving || off != nil)
                        Button("Reply") { replying = t.id }
                            .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 22, size: 11)).disabled(off != nil)
                    }
                    .help(off.map { "Off: " + $0 } ?? "")
                }
                GitSheetFailure(text: desk.failure(.init(pull.id, resolve.name)))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(settled ? 0.75 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Thread at \(t.place) by \(t.author)")
    }

    private var off: String? { desk.off(pull) }

    private func ask(_ part: GitPullDetails.Part) {
        if let prompt = details.prompt(part, on: pull) { desk.keys.ask(prompt) }
    }

    // MARK: Files

    private func files(_ detail: GitPullDetails.Detail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").font(.system(size: 12.5)).foregroundStyle(.secondary).frame(width: 14)
                Text("Files").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)
                Text(GitThreadWords.files(detail.files)).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            ForEach(detail.files) { f in
                Button { opened = OpenFile(file: f) } label: {
                    HStack(spacing: 6) {
                        Text(f.path).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 6)
                        GitCounts(additions: f.additions, deletions: f.deletions)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 3).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(f.previousPath.map { "\(f.path), was \($0)" } ?? "Its change")
                .accessibilityLabel("\(f.path), \(f.additions) added, \(f.deletions) removed")
            }
            .padding(.leading, 16)
        }
        .inspectorCard()
    }
}

/// "+4 −1".
struct GitCounts: View {
    let additions: Int
    let deletions: Int
    var body: some View {
        HStack(spacing: 4) {
            if additions > 0 { Text("+\(additions)").foregroundStyle(InspectorInk.added) }
            if deletions > 0 { Text("−\(deletions)").foregroundStyle(InspectorInk.removed) }
        }
        .font(.system(size: 11, design: .monospaced)).monospacedDigit().fixedSize()
    }
}

enum GitThreadWords {
    /// "2 unresolved · 1 resolved".
    nonisolated static func tally(open: Int, settled: Int) -> String {
        [open > 0 ? "\(open) unresolved" : nil, settled > 0 ? "\(settled) resolved" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// "4 files · +120 −8".
    nonisolated static func files(_ files: [GitPullDetails.File]) -> String {
        let added = files.reduce(0) { $0 + $1.additions }, removed = files.reduce(0) { $0 + $1.deletions }
        let counts = [added > 0 ? "+\(added)" : nil, removed > 0 ? "−\(removed)" : nil].compactMap { $0 }.joined(separator: " ")
        return (files.count == 1 ? "1 file" : "\(files.count) files") + (counts.isEmpty ? "" : " · " + counts)
    }
}

/// A box to say something on the pull request: its button asks first, with the words whole.
struct GitSayBox: View {
    let pull: GitPull
    let part: GitPullDetails.Part
    let prompt: String
    let verb: String
    var onCancel: (() -> Void)? = nil
    @Environment(GitPullDetails.self) private var details
    @Environment(GitDesk.self) private var desk
    @FocusState private var typing: Bool

    var body: some View {
        let slot = GitDesk.Slot(pull.id, part.name)
        let sending = desk.isWorking(slot)
        let off = desk.off(pull)
        let empty = details.words(part, on: pull).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 6) {
            TextField(prompt, text: Binding(get: { details.words(part, on: pull) }, set: { details.say($0, part, on: pull) }), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(2...8).focused($typing)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            HStack(spacing: 6) {
                if let off { Text("Off: " + off).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 0)
                if let onCancel { Button("Cancel", action: onCancel).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 11.5)) }
                Button(sending ? "Sending…" : verb) {
                    if let asked = details.prompt(part, on: pull) { typing = false; desk.keys.ask(asked) }
                }
                .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 24, size: 11.5))
                .disabled(sending || empty || off != nil)
                .help(off.map { "Off: " + $0 } ?? "Shows it first, and who it goes as")
            }
            GitSheetFailure(text: desk.failure(slot))
        }
        .onAppear { if onCancel != nil { typing = true } }
    }
}

/// "Run failed again…" under the checks, and what it started.
struct GitRerunRow: View {
    let pull: GitPull
    @Environment(GitPullDetails.self) private var details
    @Environment(GitDesk.self) private var desk

    var body: some View {
        if !pull.checks.failed.isEmpty {
            let slot = GitDesk.Slot(pull.id, GitPullDetails.Part.rerun.name)
            let running = desk.isWorking(slot), off = desk.off(pull)
            HStack(spacing: 8) {
                if let said = details.saidOfChecks(pull) { Text(said).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                Spacer(minLength: 4)
                Button(running ? "Asking…" : "Run failed again…") {
                    if let asked = details.prompt(.rerun, on: pull) { desk.keys.ask(asked) }
                }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11))
                .disabled(running || off != nil)
                .help(off.map { "Off: " + $0 } ?? "The failed jobs of its workflows, on GitHub; asks first")
            }
            GitSheetFailure(text: desk.failure(slot))
        }
    }
}

/// One file's change, read as it opens.
struct GitPatchSheet: View {
    let pull: GitPull
    let file: GitPullDetails.File
    let onClose: () -> Void
    @Environment(GitPullDetails.self) private var details

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.path).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    if let was = file.previousPath {
                        Text("was \(was)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 8)
                GitCounts(additions: file.additions, deletions: file.deletions)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Rectangle().fill(WindowChrome.hairline).frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(WindowChrome.hairline).frame(height: 1)
            HStack(spacing: 8) {
                Button { NSWorkspace.shared.open(pull.pr.url.appending(path: "files")) } label: { Text("Open on GitHub ↗") }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                Spacer()
                Button("Close", action: onClose).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 760, height: 560)
        .background(SettingsTheme.page)
        .task(id: file.path) { await details.readPatch(file.path, of: pull) }
    }

    @ViewBuilder private var content: some View {
        switch details.patch(file.path, of: pull) {
        case .reading, nil: Text("Reading…").font(.system(size: 12)).foregroundStyle(.secondary)
        case .failed(let why):
            VStack(spacing: 8) {
                GitSheetFailure(text: why)
                Button("Read again") { Task { await details.readPatch(file.path, of: pull) } }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            .padding(20)
        case .read(let patch):
            if let why = patch.why {
                Text(why).font(.system(size: 12)).foregroundStyle(.secondary).padding(20)
            } else {
                ScrollView { GitPatchLines(lines: patch.lines, path: file.path) }
            }
        }
    }
}

/// A patch's lines, numbered from its hunk headers, as the session's Changes draws them.
struct GitPatchLines: View {
    let lines: [DiffLine]
    /// The file, for the colours of its language.
    var path: String? = nil

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(NumberedDiff.numbered(lines).enumerated()), id: \.offset) { _, row in
                if row.0.mark == .hunk {
                    Text(row.0.text).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 10).frame(minHeight: 19).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035))
                } else {
                    line(row.0, old: row.old, new: row.new)
                }
            }
        }
    }

    private func line(_ line: DiffLine, old: Int?, new: Int?) -> some View {
        let ink: Color = line.mark == .added ? InspectorInk.added : line.mark == .removed ? InspectorInk.removed : Color.secondary
        return HStack(alignment: .top, spacing: 0) {
            Text(old.map(String.init) ?? "").frame(width: 38, alignment: .trailing).padding(.trailing, 4)
            Text(new.map(String.init) ?? "").frame(width: 38, alignment: .trailing).padding(.trailing, 6)
            Text(line.mark == .added ? "+" : line.mark == .removed ? "−" : " ").frame(width: 14, alignment: .leading)
            Text(SyntaxText.attributed(line.text, path: path, dimmed: line.mark == .removed)).foregroundStyle(Color.primary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(ink)
        .font(.system(size: AgentTypography.current.code, design: .monospaced))
        .frame(minHeight: 19).padding(.trailing, 8)
        .background(line.mark == .added ? InspectorInk.state(.finished).opacity(0.13) : line.mark == .removed ? InspectorInk.state(.error).opacity(0.13) : .clear)
    }
}
#endif
