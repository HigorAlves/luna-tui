import LunaMachine
import LunaDesign
import SwiftUI

/// The review a gate would post: the verdict and the body, each line comment as a card under the code it is on, then the replies.
/// What you change here is what the gate posts; it is held in `ReviewEditor` and shown whole in the confirm.
struct TicketReviewDraft: View {
    let review: ReviewDraft
    let workspace: TicketWorkspace
    /// Offline, or no gate waiting: nothing is changed.
    let canEdit: Bool

    @State private var readAll = false
    @State private var editingBody: String?
    @State private var editing: Int?
    @State private var text = ""

    nonisolated static func anchor(_ path: String) -> String { "review-file-" + path }

    private var editor: ReviewEditor { workspace.verbs.reviewEditor }
    private var edit: ReviewEdit { editor.current(for: review) }
    private var editable: Bool { canEdit && review.unreadable.isEmpty }

    var body: some View {
        let edit = edit, shown = edit.review
        VStack(alignment: .leading, spacing: 10) {
            header(edit, shown)
            if let note = editor.note {
                HStack(spacing: 8) {
                    Text(note).font(.system(size: 12)).foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss") { editor.dismissNote() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            if !review.unreadable.isEmpty { Text("Luna can't read its \(review.unreadable.joined(separator: ", ")), so it isn't posted from here.").font(.system(size: 12)).foregroundStyle(InspectorInk.removed) }
            bodyPart(edit)
            ForEach(Array(review.comments.enumerated()), id: \.offset) { i, c in finding(i, c, edit, first: review.comments.firstIndex { $0.path == c.path } == i) }
            if !review.threadReplies.isEmpty { replies }
        }
        .task(id: review) {
            editor.reconcile(review)
            workspace.loadReviewPatches(for: review.comments.map(\.path))
        }
    }

    // MARK: Header

    private func header(_ edit: ReviewEdit, _ shown: ReviewDraft) -> some View {
        HStack(spacing: 8) {
            Text("The review it would post").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.85))
            verdict(edit, shown.event)
            Text(ReviewWords.counts(shown)).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if edit.isEdited, editable { Button("Restore all") { editor.change(review) { $0.restoreAll() } }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func verdict(_ edit: ReviewEdit, _ event: ReviewDraft.Event) -> some View {
        let chip = HStack(spacing: 4) {
            Text(ReviewWords.verdict(event))
            if editable { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
            if edit.isEventEdited { Text("· edited").fontWeight(.regular) }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .padding(.horizontal, 9).padding(.vertical, 3)
        .foregroundStyle(Self.ink(event))
        .background(Self.ink(event).opacity(0.14), in: Capsule())
        return Group {
            if editable {
                Menu {
                    ForEach([ReviewDraft.Event.approve, .requestChanges, .comment], id: \.self) { e in
                        Button(ReviewWords.verdict(e)) { editor.change(review) { $0.setEvent(e) } }
                    }
                    if edit.isEventEdited { Divider(); Button("Restore \(ReviewWords.verdict(review.event))") { editor.change(review) { $0.restoreEvent() } } }
                } label: { chip }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Change the verdict GitHub records")
            } else { chip }
        }
    }

    static func ink(_ event: ReviewDraft.Event) -> Color {
        switch event {
        case .approve: InspectorInk.added
        case .requestChanges: InspectorInk.removed
        case .comment: InspectorInk.working
        case .unknown: InspectorInk.approval
        }
    }

    // MARK: Body

    @ViewBuilder private func bodyPart(_ edit: ReviewEdit) -> some View {
        let shown = edit.body
        VStack(alignment: .leading, spacing: 6) {
            if let draft = editingBody {
                field(draft, binding: Binding(get: { editingBody ?? "" }, set: { editingBody = $0 }), save: { editor.change(review) { $0.setBody(editingBody ?? "") }; editingBody = nil }, cancel: { editingBody = nil }, saveable: true)
            } else if !shown.isEmpty {
                if readAll || !ReviewWords.isLong(shown) { TicketText(shown) }
                else { Text(Self.inline(shown)).font(.system(size: 12.5)).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading) }
                HStack(spacing: 12) {
                    if ReviewWords.isLong(shown) { link(readAll ? "Show less" : "Read all") { readAll.toggle() } }
                    if editable { link("Edit body") { editingBody = shown } }
                    if edit.isBodyEdited { Text("edited").font(.system(size: 11)).foregroundStyle(InspectorInk.approval); link("Restore") { editor.change(review) { $0.restoreBody() } } }
                }
            } else if editable {
                HStack(spacing: 12) {
                    Text("No body.").font(.system(size: 12)).foregroundStyle(.secondary)
                    link("Edit body") { editingBody = "" }
                    if edit.isBodyEdited { link("Restore") { editor.change(review) { $0.restoreBody() } } }
                }
            }
        }
        .inspectorCard()
    }

    nonisolated static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    // MARK: Findings

    private func finding(_ i: Int, _ c: ReviewDraft.Comment, _ edit: ReviewEdit, first: Bool) -> some View {
        let removed = edit.isRemoved(commentAt: i)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let tag = ReviewSeverity.parse(edit.text(ofCommentAt: i)) { InspectorPill(text: tag.label.uppercased(), fill: Self.ink(tag).opacity(0.14), ink: Self.ink(tag)) }
                if c.unsure == true { InspectorPill(text: "UNSURE", fill: Color.secondary.opacity(0.14), ink: .secondary) }
                Text(verbatim: "\(c.path):\(c.line)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if c.side == "LEFT" { Text("old side").font(.system(size: 11)).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                if removed {
                    Text("removed").font(.system(size: 11)).foregroundStyle(InspectorInk.removed)
                    link("Restore") { editor.change(review) { $0.restore(commentAt: i) } }
                } else {
                    if edit.isEdited(commentAt: i) {
                        Text("edited").font(.system(size: 11)).foregroundStyle(InspectorInk.approval)
                        link("Restore") { editing = nil; editor.change(review) { $0.restore(commentAt: i) } }
                    }
                    if editable, editing != i {
                        link("Edit") { text = edit.text(ofCommentAt: i); editing = i }
                        link("Remove") { editing = nil; editor.change(review) { $0.remove(commentAt: i) } }
                    }
                }
            }
            if !removed {
                hunk(c)
                if editing == i {
                    field(text, binding: $text, save: { editor.change(review) { $0.setComment(at: i, text) }; editing = nil }, cancel: { editing = nil }, saveable: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else { TicketText(edit.text(ofCommentAt: i)) }
            }
        }
        .inspectorCard()
        .opacity(removed ? 0.6 : 1)
        .id(first ? Self.anchor(c.path) : "review-comment-\(i)")
    }

    @ViewBuilder private func hunk(_ c: ReviewDraft.Comment) -> some View {
        switch workspace.reviewPatches[c.path] {
        case .text(let patch):
            if let w = ReviewHunk.window(patch: patch, line: c.line, side: c.side) { DiffView(lines: w.lines, path: c.path) }
            else { note("Line \(c.line) isn't in the patch, so the comment is shown alone.") }
        case .unreadable: note("The patch couldn't be read, so the comment is shown alone.")
        case .reading, nil: EmptyView()
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.system(size: 11)).foregroundStyle(.secondary) }

    private func field(_ value: String, binding: Binding<String>, save: @escaping () -> Void, cancel: @escaping () -> Void, saveable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Your words", text: binding, axis: .vertical).textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(2...12)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
            HStack(spacing: 6) {
                Button("Save", action: save).buttonStyle(InspectorButtonStyle(tone: .primary, height: 24, size: 11)).disabled(!saveable)
                Button("Cancel", action: cancel).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 11))
            }
        }
    }

    private func link(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(InspectorInk.working)
    }

    static func ink(_ tag: ReviewSeverity) -> Color {
        switch tag.kind {
        case .blocker: InspectorInk.removed
        case .suggestion: InspectorInk.approval
        case .question: InspectorInk.question
        case .nit, .other: .secondary
        }
    }

    // MARK: Replies

    private var replies: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Replies").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.85))
            ForEach(Array(review.threadReplies.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: r.path.map { $0 + (r.line.map { ":\($0)" } ?? "") } ?? "A thread on the pull request").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(r.resolve ? "resolves the thread" : "leaves it open").font(.system(size: 11)).foregroundStyle(r.resolve ? InspectorInk.added : .secondary)
                    }
                    TicketText(r.body)
                }
                .inspectorCard()
            }
        }
    }
}
