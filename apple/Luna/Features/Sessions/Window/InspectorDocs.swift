import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The plan's two answers and a doc's Send now, through the one decision
/// path (`HookServer.decide`) and the session's own send: never a second.
@MainActor
enum PlanAnswer {
    /// Approve and build: the plan's request allowed. With comments, they
    /// join the turn under way as build notes.
    static func approve(_ approval: AgentApproval, session: AgentSession, notes: [ReviewComment], hook: HookServer = .shared,
                        onReview: @escaping (String, ReviewDestination) async -> Bool) {
        hook.decide(.allow, for: UUID(uuidString: approval.id))
        guard !notes.isEmpty else { return }
        let words = "Build notes from my review of the plan.\n" + DiffReview.message(notes, root: session.cwd, to: .now)
        Task { _ = await onReview(words, .now) }
    }

    /// Send review · keep planning: the request denied with the review as its
    /// words, so Claude stays in plan mode and rewrites the plan.
    static func revise(_ approval: AgentApproval, session: AgentSession, review: [ReviewComment], hook: HookServer = .shared) {
        hook.decide(.deny, for: UUID(uuidString: approval.id), message: DiffReview.planReview(review, root: session.cwd))
    }
}

/// The review being gathered, at the foot of Changes and Docs alike: one
/// review, code and docs together. With a plan waiting its two answers lead.
struct ReviewFoot: View {
    @Environment(ReviewTray.self) private var reviewTray
    let session: AgentSession
    let onReview: (String, ReviewDestination) async -> Bool

    var body: some View {
        if let review = reviewTray.comments[session.id], !review.isEmpty {
            let plan = session.pendingApproval?.kind == .plan ? session.pendingApproval : nil
            ReviewTrayView(session: session, comments: review, plan: plan) { choice in
                let ids = Set(review.map(\.id))
                switch choice {
                case .revise:
                    guard let plan else { return }
                    PlanAnswer.revise(plan, session: session, review: reviewTray.take(ids, for: session.id))
                case .approve:
                    guard let plan else { return }
                    PlanAnswer.approve(plan, session: session, notes: reviewTray.take(ids, for: session.id), onReview: onReview)
                case .to(let destination):
                    let root = session.cwd
                    Task {
                        await reviewTray.send(for: session.id) { review in
                            await onReview(DiffReview.message(review, root: root, to: destination), destination)
                        }
                    }
                }
            }
        }
    }
}

/// Inspector → Docs: the Markdown and text Claude wrote or edited this
/// session, a plan waiting on you first; a click reads one beside the thread.
struct DocsTab: View {
    @Environment(ReviewTray.self) private var reviewTray
    let session: AgentSession
    let docs: [SessionDoc]
    let onReview: (String, ReviewDestination) async -> Bool
    @Environment(InspectorSelection.self) private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter = Filter.all

    enum Filter: Hashable { case all, commented }

    var body: some View {
        VStack(spacing: 0) {
            if let id = selection.doc, let doc = docs.first(where: { $0.id == id }) {
                DocReader(session: session, doc: doc, onBack: { selection.doc = nil }, onReview: onReview)
                    .id(doc.id)
            } else {
                list
            }
            ReviewFoot(session: session, onReview: onReview)
        }
        .animation(Motion.fade(reduceMotion), value: selection.doc)
    }

    /// Every comment on a doc, waiting in the review or sent.
    private func comments(on doc: SessionDoc) -> Int {
        let key = DocReader.commentPath(doc)
        let all = (reviewTray.comments[session.id] ?? []) + (reviewTray.sent[session.id] ?? [])
        return all.filter { $0.doc != nil && $0.path == key }.count
    }

    private var list: some View {
        let commented = docs.filter { comments(on: $0) > 0 }
        let shown = filter == .all ? docs : commented
        let waiting = shown.filter(\.waiting), written = shown.filter { !$0.waiting }
        let history = docs.first(where: \.waiting).flatMap { $0.versions.count > 1 ? $0 : nil }
            ?? docs.first { $0.versions.count > 1 && $0.kind != .tasks }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        ThemedSegments(segments: [ThemedSegment(id: Filter.all, label: "All \(docs.count)"),
                                                  ThemedSegment(id: Filter.commented, label: "With comments \(commented.count)")],
                                       selection: $filter)
                            .fixedSize()
                        Spacer()
                        Text("Newest first").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 6)
                    if docs.isEmpty {
                        Text("No docs yet. Plans, notes and reports Claude writes show here.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
                    }
                    if !waiting.isEmpty {
                        heading("Waiting on you")
                        ForEach(waiting) { row($0) }
                    }
                    if !written.isEmpty {
                        heading("Written this session").padding(.top, waiting.isEmpty ? 0 : 8)
                        ForEach(written) { row($0) }
                    }
                    if let history { versions(history).padding(.top, 12) }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
            Spacer(minLength: 0)
            // While a review is gathered the list keeps the room.
            if reviewTray.comments[session.id]?.isEmpty != false { landsHere }
            Divider()
            HStack {
                Text("Click to read · comments carry across versions")
                Spacer()
                let reveal = docs.first(where: { $0.waiting && !$0.path.isEmpty }) ?? docs.first { !$0.path.isEmpty }
                Button {
                    if let path = reveal?.path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                } label: { Label("Show in Finder", systemImage: "arrow.up.forward.square") }
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                    .disabled(reveal == nil)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    /// What lands here, said once under the list.
    private var landsHere: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "doc.text").font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 1)
            Text("\(Text("What lands here. ").bold().foregroundStyle(.primary))Markdown and text Claude wrote or edited this session: plan-mode plans, notes, reports, the task list, even outside the folder. Code stays in Changes; a doc inside the repo shows in both, as a diff there and rendered here.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
    }

    private func row(_ doc: SessionDoc) -> some View {
        let count = comments(on: doc)
        return Button { selection.doc = doc.id } label: {
            HStack(alignment: .top, spacing: 10) {
                DocTile(kind: doc.kind, waiting: doc.waiting)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(doc.name).font(.system(size: 13, weight: doc.waiting ? .semibold : .regular)).lineLimit(1)
                        DocTag(kind: doc.kind)
                        Spacer(minLength: 4)
                        if count > 0 { CommentCount(count: count) }
                    }
                    Text(DocWords.place(doc)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    Text(DocWords.subline(doc)).font(.system(size: 11))
                        .foregroundStyle(doc.waiting ? InspectorInk.approval : Color.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(doc.waiting ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                if doc.waiting {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(InspectorInk.state(.approval).opacity(0.45))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(doc.path.isEmpty ? doc.name : doc.path)
    }

    /// The doc's versions, newest first, with Compare.
    private func versions(_ doc: SessionDoc) -> some View {
        let texts = doc.versions.map { $0.text ?? "" }
        let sent = (reviewTray.sent[session.id] ?? []).filter { $0.path == DocReader.commentPath(doc) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(doc.name) · versions").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Compare v\(doc.versions.count - 1) → v\(doc.versions.count)") { selection.doc = doc.id }
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11, ink: SettingsTheme.accent))
            }
            ForEach(doc.versions.reversed(), id: \.number) { v in
                let newest = v.number == doc.versions.count
                let addressed = sent.filter {
                    guard let d = $0.doc else { return false }
                    return DocBlocks.state(anchor: d.anchor, madeOn: d.version, versions: Array(texts.prefix(v.number))) == .addressed(version: v.number)
                }.count
                let reviewed = sent.contains { $0.doc?.version == v.number }
                HStack(spacing: 8) {
                    Circle().fill(newest ? SettingsTheme.accent : .clear)
                        .overlay(Circle().strokeBorder(newest ? .clear : Color.secondary, lineWidth: 1.5))
                        .frame(width: 8, height: 8)
                    Text("v\(v.number)").fontWeight(newest ? .semibold : .regular)
                    Text(DocWords.versionLine(texts: texts, version: v.number, turn: v.turn)).foregroundStyle(.secondary)
                    Spacer()
                    if addressed > 0 {
                        Text("\(addressed) addressed").font(.system(size: 11, weight: .semibold)).foregroundStyle(InspectorInk.added)
                    } else if reviewed {
                        Text("your review sent").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12))
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        .padding(.horizontal, 4)
    }
}

/// One doc read in the inspector: Rendered or Source, its versions, a
/// comment on a block, and what became of the comments sent.
struct DocReader: View {
    @Environment(ReviewTray.self) private var reviewTray
    let session: AgentSession
    let doc: SessionDoc
    let onBack: () -> Void
    let onReview: (String, ReviewDestination) async -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var version: Int
    @State private var view = Mode.rendered
    @State private var showChanges = true
    /// The block the comment box is open on.
    @State private var picked: String?
    @State private var hovered: String?
    @State private var kind = ReviewComment.Kind.fix
    @State private var text = ""
    /// The newest version read from disk, when the tool calls couldn't rebuild it.
    @State private var disk: String?
    @FocusState private var typing: Bool

    enum Mode: Hashable { case rendered, source }

    /// `version`, `picking` and `draft` open it on a version with the box on a
    /// block, for the snapshots; the window opens it on the newest.
    init(session: AgentSession, doc: SessionDoc, onBack: @escaping () -> Void,
         onReview: @escaping (String, ReviewDestination) async -> Bool,
         version: Int? = nil, picking: String? = nil, draft: String = "", source: Bool = false) {
        self.session = session; self.doc = doc; self.onBack = onBack; self.onReview = onReview
        _version = State(initialValue: version ?? max(1, doc.versions.count))
        _view = State(initialValue: source ? .source : .rendered)
        _picked = State(initialValue: picking)
        _text = State(initialValue: draft)
    }

    /// What a doc's comments name as their file: its path, or its name when it has none.
    nonisolated static func commentPath(_ doc: SessionDoc) -> String { doc.path.isEmpty ? doc.name : doc.path }

    private var texts: [String] {
        var t = doc.versions.map { $0.text ?? "" }
        if let last = doc.versions.last, last.text == nil, !t.isEmpty { t[t.count - 1] = disk ?? "" }
        return t
    }
    private var shown: String { texts.indices.contains(version - 1) ? texts[version - 1] : "" }
    private var pending: [ReviewComment] {
        (reviewTray.comments[session.id] ?? []).filter { $0.doc != nil && $0.path == Self.commentPath(doc) }
    }
    private var sent: [ReviewComment] {
        (reviewTray.sent[session.id] ?? []).filter { $0.doc != nil && $0.path == Self.commentPath(doc) }
    }
    private var plan: AgentApproval? { doc.waiting && session.pendingApproval?.kind == .plan ? session.pendingApproval : nil }
    private var changes: [DocBlocks.Change] {
        if showChanges, version > 1, texts.indices.contains(version - 1) {
            return DocBlocks.compare(old: texts[version - 2], new: texts[version - 1])
        }
        return DocBlocks.parse(shown).map { DocBlocks.Change(block: $0, isChanged: false, isNew: false, words: []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if view == .rendered { rendered } else { source }
                    let gone = sent.filter { c in (c.doc?.version ?? 0) <= version && !changes.contains { $0.block.anchor == c.doc?.anchor } }
                    if !gone.isEmpty {
                        Text("If the block a comment sat on is gone, the comment shows Outdated and keeps its old text.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.top, 10)
                        ForEach(gone) { note($0) }
                    }
                }
                .padding(.leading, 6).padding(.trailing, 10).padding(.vertical, 14)
                .animation(Motion.select(reduceMotion), value: picked)
            }
            .background(.background)
            if version == doc.versions.count, !sent.isEmpty || plan != nil { handled }
        }
        .task(id: doc.latest?.number) {
            // Only what the tool calls couldn't rebuild, read once when shown.
            guard doc.latest?.text == nil, !doc.path.isEmpty, !HookServer.isTestHost else { return }
            let path = doc.path
            disk = await Task.detached { try? String(contentsOfFile: path, encoding: .utf8) }.value
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                InspectorIconButton(symbol: "chevron.left", help: "Back to all docs", action: onBack)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(doc.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        DocTag(kind: doc.kind)
                    }
                    Text(DocWords.header(doc, version: version)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                ThemedSegments(segments: [ThemedSegment(id: Mode.rendered, label: "Rendered"),
                                          ThemedSegment(id: Mode.source, label: "Source")], selection: $view)
                    .fixedSize()
                if !doc.path.isEmpty {
                    InspectorIconButton(symbol: "arrow.up.forward.square", help: "Open in editor") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: doc.path))
                    }
                }
            }
            if doc.versions.count > 1 {
                HStack(spacing: 8) {
                    ThemedSegments(segments: doc.versions.map { ThemedSegment(id: $0.number, label: "v\($0.number)") }, selection: $version)
                        .fixedSize()
                    Spacer()
                    if version > 1 {
                        Toggle(isOn: $showChanges) { Text("Show changes").font(.system(size: 11)) }
                            .toggleStyle(.checkbox).tint(InspectorInk.state(.finished))
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    // MARK: - Rendered

    private var rendered: some View {
        let numbers = pinNumbers
        return ForEach(changes) { change in
            let block = change.block
            blockRow(change, pin: numbers[block.anchor])
            ForEach(comments(on: block.anchor)) { note($0) }
            if picked == block.anchor { box(block) }
        }
    }

    /// Each commented block's pin number, in reading order.
    private var pinNumbers: [String: Int] {
        var out: [String: Int] = [:]
        let anchors = Set((pending + sent).filter { ($0.doc?.version ?? 0) <= version }.compactMap(\.doc?.anchor))
        for c in changes where anchors.contains(c.block.anchor) { out[c.block.anchor] = out.count + 1 }
        return out
    }

    /// A block's comments made on the version shown or before it.
    private func comments(on anchor: String) -> [ReviewComment] {
        (pending + sent).filter { $0.doc?.anchor == anchor && ($0.doc?.version ?? 0) <= version }
    }

    private func blockRow(_ change: DocBlocks.Change, pin: Int?) -> some View {
        let block = change.block
        let on = picked == block.anchor
        let marked = showChanges && change.isChanged && version > 1
        return HStack(alignment: .top, spacing: 0) {
            ZStack {
                if on {
                    Image(systemName: "plus").font(.system(size: 9, weight: .heavy)).foregroundStyle(SettingsTheme.onAccent)
                        .frame(width: 16, height: 16).background(SettingsTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                } else if let pin {
                    Text("\(pin)").font(.system(size: 9.5, weight: .bold)).foregroundStyle(InspectorInk.question)
                        .frame(width: 16, height: 16).background(InspectorInk.state(.question).opacity(0.18), in: Circle())
                } else if hovered == block.anchor {
                    Image(systemName: "plus").font(.system(size: 9, weight: .heavy)).foregroundStyle(SettingsTheme.accent)
                        .frame(width: 16, height: 16).background(SettingsTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .frame(width: 22).padding(.top, 3)
            DocBlockText(change: change, marked: marked)
                .padding(.vertical, 3).padding(.trailing, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, { if case .heading = block.kind { return 6 } else { return 0 } }())
        .background(on ? SettingsTheme.accent.opacity(0.10) : marked ? InspectorInk.state(.finished).opacity(0.10) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .leading) {
            if on || marked {
                Rectangle().fill(on ? SettingsTheme.accent : InspectorInk.state(.finished)).frame(width: 3)
            }
        }
        .contentShape(.rect)
        .onHover { hovered = $0 ? block.anchor : (hovered == block.anchor ? nil : hovered) }
        .onTapGesture { open(block.anchor) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Comment on \(block.anchor)")
        .accessibilityAction { open(block.anchor) }
    }

    private func open(_ anchor: String) {
        if picked == anchor { picked = nil; return }
        picked = anchor
        typing = true
    }

    // MARK: - Source

    private var source: some View {
        let lines = shown.components(separatedBy: "\n")
        let blocks = changes.map(\.block)
        return ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
            let number = i + 1
            let block = blocks.first { $0.lines.contains(number) }
            let on = block.map { $0.anchor == picked } ?? false
            HStack(spacing: 0) {
                Color.clear.frame(width: 18)
                Text("\(number)").foregroundStyle(.tertiary).frame(width: 26, alignment: .trailing).padding(.trailing, 8)
                Text(Self.sourceLine(line)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 11, design: .monospaced))
            .frame(minHeight: 19)
            .background(on ? SettingsTheme.accent.opacity(0.12) : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(SettingsTheme.accent).frame(width: 3) } }
            .contentShape(.rect)
            .onTapGesture { if let block { open(block.anchor) } }
            if let block, block.lines.upperBound == number {
                ForEach(comments(on: block.anchor)) { note($0).padding(.leading, 22) }
                if picked == block.anchor { box(block) }
            }
        }
    }

    /// A Markdown line with its heading marks in the accent.
    private static func sourceLine(_ line: String) -> AttributedString {
        var out = AttributedString(line)
        let hashes = line.prefix { $0 == "#" }.count
        if hashes > 0, let r = out.range(of: String(repeating: "#", count: hashes)) {
            out[r].foregroundColor = SettingsTheme.accent
            out[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return out
    }

    // MARK: - Comments

    private func note(_ c: ReviewComment) -> some View {
        let isPending = pending.contains { $0.id == c.id }
        let state = c.doc.map { DocBlocks.state(anchor: $0.anchor, madeOn: $0.version, versions: Array(texts.prefix(version))) } ?? .open
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                KindTag(kind: c.kind)
                if isPending {
                    Text("“\(c.excerpt.prefix(40))” · in your review").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                } else if case .addressed = state {
                    Label(DocWords.state(state), systemImage: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(InspectorInk.added)
                } else {
                    Text(DocWords.state(state)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if isPending {
                    Button("Edit") { reopen(c) }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                        .help("Take it out of the review and open it here again")
                    Button("Remove") { reviewTray.remove(c.id, for: session.id) }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Button("Resolve") { reviewTray.resolve(c.id, for: session.id) }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                }
            }
            Text(c.text).font(.system(size: 12)).foregroundStyle(isPending ? Color.primary : Color.secondary)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsTheme.page, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        .padding(.leading, 22).padding(.trailing, 8).padding(.top, 2).padding(.bottom, 6)
    }

    private func reopen(_ c: ReviewComment) {
        reviewTray.remove(c.id, for: session.id)
        kind = c.kind
        text = c.text
        picked = c.doc?.anchor
        typing = true
    }

    /// The comment box on a block: the kind, the words, Add to review or Send now.
    private func box(_ block: DocBlock) -> some View {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            CommentKindRow(kind: $kind, place: block.anchor)
            TextField(FileDiff.prompt(kind), text: $text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(2...8).font(.system(size: 12.5))
                .focused($typing)
                .onKeyPress(.escape) { picked = nil; text = ""; return .handled }
                .accessibilityLabel("Comment on \(block.anchor)")
            CommentActions(canSend: !empty,
                           sendHelp: plan != nil ? "Sends this comment as your review: Claude keeps planning" : "Sends this one comment to the session now",
                           onCancel: { picked = nil; text = "" }, onAdd: { finish(block, now: false) }, onSend: { finish(block, now: true) })
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.accent, lineWidth: 1.5))
        .shadow(color: Color(red: 30 / 255, green: 20 / 255, blue: 70 / 255).opacity(0.12), radius: 11, y: 8)
        .padding(.leading, 22).padding(.trailing, 8).padding(.top, 4).padding(.bottom, 8)
        .transition(.opacity)
    }

    private func finish(_ block: DocBlock, now: Bool) {
        let first = block.body.split(separator: "\n").first.map(String.init) ?? ""
        let comment = ReviewComment(path: Self.commentPath(doc), lines: block.lines, excerpt: String(first.prefix(120)), kind: kind,
                                    text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                    doc: .init(anchor: block.anchor, version: version))
        picked = nil
        text = ""
        guard now else { reviewTray.add(comment, for: session.id); return }
        reviewTray.add(comment, for: session.id)
        if let plan {
            PlanAnswer.revise(plan, session: session, review: reviewTray.take([comment.id], for: session.id))
            return
        }
        Task {
            // Not sent: it waits in the tray, not lost.
            await reviewTray.send(for: session.id) { review in
                guard let mine = review.first(where: { $0.id == comment.id }) else { return false }
                return await onReview(DiffReview.message([mine], root: session.cwd, to: .now), .now)
            }
        }
    }

    // MARK: - The next version

    /// "2 of 2 comments handled", Comment again, Approve and build.
    private var handled: some View {
        let states = sent.compactMap { c in c.doc.map { DocBlocks.state(anchor: $0.anchor, madeOn: $0.version, versions: texts) } }
        let done = states.filter { $0 != .open }.count
        return HStack(spacing: 6) {
            if !sent.isEmpty {
                Text("\(done) of \(sent.count) comment\(sent.count == 1 ? "" : "s") handled").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if showChanges, version > 1 {
                Button("Comment again") { showChanges = false }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 26))
                    .help("Hide the changes and comment on this version")
            }
            if let plan, reviewTray.comments[session.id]?.isEmpty != false {
                Button("Approve and build") { PlanAnswer.approve(plan, session: session, notes: [], onReview: onReview) }
                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 26))
                    .help("Leaves plan mode: Claude builds this plan")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(SettingsTheme.page)
        .overlay(alignment: .top) { Divider() }
    }
}

/// A block's text as Rendered draws it; with Show changes, its words struck or added.
struct DocBlockText: View {
    let change: DocBlocks.Change
    let marked: Bool

    var body: some View {
        let block = change.block
        switch block.kind {
        case .heading(let level):
            text.font(.system(size: level == 1 ? 17 : level == 2 ? 14 : 13, weight: .semibold))
        case .paragraph:
            text.font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.85))
        case .item(let n):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n.map { "\($0)." } ?? "•").font(.system(size: 12.5)).foregroundStyle(.secondary)
                text.font(.system(size: 12.5))
            }
        case .task(let done):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: done ? "checkmark.square.fill" : "square").font(.system(size: 11))
                    .foregroundStyle(done ? InspectorInk.added : Color.secondary)
                text.font(.system(size: 12.5)).foregroundStyle(done ? Color.secondary : Color.primary)
            }
        case .code:
            text.font(.system(size: 11, design: .monospaced))
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        case .quote:
            text.font(.system(size: 12.5)).foregroundStyle(.secondary)
                .padding(.leading, 8).overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 2) }
        case .tableRow:
            Text(Self.inline(block.body.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "  ·  ")))
                .font(.system(size: 12))
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private var text: Text {
        guard marked, !change.isNew else { return Text(Self.inline(change.block.body)) }
        return Text(Self.marked(change.words))
    }

    /// Inline Markdown (code, emphasis, links); the raw text if it doesn't parse.
    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    /// Words struck where they went, washed green where they came.
    @MainActor static func marked(_ words: [DocBlocks.Word]) -> AttributedString {
        var out = AttributedString()
        for (i, w) in words.enumerated() {
            // The Markdown's own marks would read as words struck or added.
            var piece = AttributedString(w.text.filter { $0 != "*" && $0 != "`" && $0 != "_" })
            switch w.mark {
            case .same: break
            case .added: piece.backgroundColor = InspectorInk.state(.finished).opacity(0.22)
            case .removed:
                piece.strikethroughStyle = .single
                piece.foregroundColor = InspectorInk.removed
                piece.backgroundColor = InspectorInk.state(.error).opacity(0.14)
            }
            out += piece
            if i < words.count - 1 { out += AttributedString(" ") }
        }
        return out
    }
}

/// A doc's kind as its tag: PLAN in the approval's amber, EDITED green, TASKS blue, NOTES grey.
struct DocTag: View {
    let kind: SessionDoc.Kind
    var body: some View {
        switch kind {
        case .plan: InspectorPill(text: kind.tag, fill: InspectorInk.state(.approval).opacity(0.16), ink: InspectorInk.approval)
        case .edited: InspectorPill(text: kind.tag, fill: InspectorInk.state(.finished).opacity(0.14), ink: InspectorInk.added)
        case .tasks: InspectorPill(text: kind.tag, fill: InspectorInk.state(.working).opacity(0.16), ink: InspectorInk.working)
        case .notes: InspectorPill(text: kind.tag, fill: Color.primary.opacity(0.06), ink: .secondary)
        }
    }
}

/// A doc's page as a tile: amber while it waits on you.
struct DocTile: View {
    let kind: SessionDoc.Kind
    var waiting = false
    var size = CGSize(width: 26, height: 30)
    var body: some View {
        Image(systemName: kind == .tasks ? "checklist" : "doc.text")
            .font(.system(size: size.width * 0.5))
            .foregroundStyle(waiting ? InspectorInk.approval : Color.secondary)
            .frame(width: size.width, height: size.height)
            .background(waiting ? InspectorInk.state(.approval).opacity(0.10) : Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(waiting ? InspectorInk.state(.approval).opacity(0.4) : Color.primary.opacity(0.12)))
            .accessibilityHidden(true)
    }
}

/// A speech bubble and how many comments sit on a doc.
struct CommentCount: View {
    let count: Int
    var body: some View {
        Label("\(count)", systemImage: "text.bubble")
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(SettingsTheme.accent)
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("\(count) comment\(count == 1 ? "" : "s")")
    }
}
