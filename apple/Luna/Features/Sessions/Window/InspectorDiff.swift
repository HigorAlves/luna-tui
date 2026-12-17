import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// One file's change (the session study's Changes and DiffReview): a header
/// that stays while it scrolls, with Open, Copy path and the files above and
/// below; lines numbered from the hunk headers; long unchanged runs folded.
/// A click on a line, or a shift-click across several, opens a comment
/// under them; a comment already in the review sits under its lines.
struct FileDiff: View {
    /// The lines being commented on: which edit, which of its lines.
    typealias Selection = (edit: Int, lines: ClosedRange<Int>)

    let path: String
    let root: URL
    var status: ChangeTree.Status = .modified
    let edits: [ToolRecord]
    /// The turns whose edits made it, for the footer.
    var turns: [Int] = []
    /// The review's comments; those anchored on these edits show under their lines.
    var notes: [ReviewComment] = []
    /// The file a step up (-1) or down (+1) the list, as an action; nil at an end.
    var onStep: (Int) -> (() -> Void)? = { _ in nil }
    /// A comment written on lines: added to the review, or sent now.
    var onComment: ((ReviewComment, _ sendNow: Bool) -> Void)? = nil
    /// Takes a comment back out of the review, to edit it again.
    var onTakeBack: (ReviewComment) -> Void = { _ in }
    @State private var opened: Set<Int> = []
    @State private var copied = false
    @State private var selection: Selection?
    @State private var hovered: (edit: Int, line: Int)?
    @State private var kind = ReviewComment.Kind.fix
    @State private var text = ""
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(path: String, root: URL, status: ChangeTree.Status = .modified, edits: [ToolRecord], turns: [Int] = [],
         notes: [ReviewComment] = [], onStep: @escaping (Int) -> (() -> Void)? = { _ in nil },
         onComment: ((ReviewComment, Bool) -> Void)? = nil, onTakeBack: @escaping (ReviewComment) -> Void = { _ in },
         selecting: Selection? = nil, draft: String = "") {
        self.path = path; self.root = root; self.status = status; self.edits = edits; self.turns = turns
        self.notes = notes; self.onStep = onStep; self.onComment = onComment; self.onTakeBack = onTakeBack
        _selection = State(initialValue: selecting)
        _text = State(initialValue: draft)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(edits.enumerated()), id: \.element.id) { e, edit in
                            if e > 0 { Divider().padding(.vertical, 4) }
                            let anchored = DiffReview.notes(notes, edit: edit.id)
                            ForEach(Array(NumberedDiff.rows(edit.diff, opened: opened).enumerated()), id: \.offset) { _, row in
                                rowView(row, edit: e)
                                if case .line(_, _, _, let index) = row {
                                    ForEach(anchored[index] ?? []) { note($0, edit: e) }
                                    if let sel = selection, sel.edit == e, sel.lines.upperBound == index {
                                        box(edit, lines: sel.lines)
                                    }
                                }
                            }
                        }
                    } header: { header }
                }
                .animation(Motion.fade(reduceMotion), value: selection?.lines)
            }
            footer
        }
        .background(.background)
    }

    // MARK: - Header and footer

    private var header: some View {
        let folder = ChangeTree.relative((path as NSString).deletingLastPathComponent, to: root.standardizedFileURL.path)
        let up = onStep(-1), down = onStep(1)
        return HStack(spacing: 4) {
            Text(status.rawValue)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(status == .added ? InspectorInk.added : InspectorInk.approval)
                .frame(width: 12)
            HStack(spacing: 0) {
                if !folder.isEmpty {
                    Text(folder + "/").foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).layoutPriority(0)
                }
                Text((path as NSString).lastPathComponent).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
            }
            .font(.system(size: 11.5, design: .monospaced))
            Spacer(minLength: 6)
            Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                .help("Open the file in its app")
            chip(copied ? "checkmark" : "doc.on.doc", help: "Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
                copied = true
            }
            chip("chevron.up", help: "Previous file", action: up)
            chip("chevron.down", help: "Next file", action: down)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.background)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func chip(_ symbol: String, help: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .medium)).frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(action == nil ? Color.secondary.opacity(0.4) : Color.primary)
        .disabled(action == nil)
        .help(help)
        .accessibilityLabel(help)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text(FileHistory.line(edits: edits.count, turns: turns))
            Spacer(minLength: 6)
            if onComment != nil { Text("Click a line, shift-click for several").lineLimit(1) }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: - Rows

    @ViewBuilder private func rowView(_ row: NumberedDiff.Row, edit: Int) -> some View {
        switch row {
        case .fold(let count, let from):
            Button { opened.insert(from) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    Text("\(count) unchanged line\(count == 1 ? "" : "s")")
                }
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
                .padding(.horizontal, 10)
                .background(Color.primary.opacity(0.035))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Show them")
        case .line(let line, let old, let new, let index):
            if line.mark == .hunk {
                Text(line.text).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 10).frame(minHeight: 19)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035))
            } else {
                lineRow(line, old: old, new: new, index: index, edit: edit)
            }
        }
    }

    private func lineRow(_ line: DiffLine, old: Int?, new: Int?, index: Int, edit: Int) -> some View {
        let picked = selection.map { $0.edit == edit && $0.lines.contains(index) } ?? false
        let hover = hovered.map { $0.edit == edit && $0.line == index } ?? false
        let first = selection.map { $0.edit == edit && $0.lines.lowerBound == index } ?? false
        let ink: Color = line.mark == .added ? InspectorInk.added : line.mark == .removed ? InspectorInk.removed : Color.secondary
        return HStack(alignment: .top, spacing: 0) {
            ZStack {
                if onComment != nil, first || (hover && selection == nil) {
                    Image(systemName: "plus.square.fill").font(.system(size: 16)).foregroundStyle(SettingsTheme.accent)
                }
            }
            .frame(width: 18, height: 19)
            Text(old.map(String.init) ?? "").frame(width: 30, alignment: .trailing).padding(.trailing, 4)
                .foregroundStyle(line.mark == .same ? Color.secondary.opacity(0.7) : ink)
            Text(new.map(String.init) ?? "").frame(width: 30, alignment: .trailing).padding(.trailing, 6)
                .foregroundStyle(line.mark == .same ? Color.secondary.opacity(0.7) : ink)
            Text(line.mark == .added ? "+" : line.mark == .removed ? "−" : " ").frame(width: 14, alignment: .leading)
                .foregroundStyle(ink)
            Text(SyntaxText.attributed(line.text, path: path, dimmed: line.mark == .removed)).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.system(size: AgentTypography.current.code, design: .monospaced))
        .frame(minHeight: 19)
        .padding(.trailing, 8)
        // A picked line wears the accent instead of its green or red, as the study draws it.
        .background(picked ? SettingsTheme.accent.opacity(0.14)
                    : line.mark == .added ? InspectorInk.state(.finished).opacity(0.13)
                    : line.mark == .removed ? InspectorInk.state(.error).opacity(0.13) : .clear)
        .overlay(alignment: .leading) { if picked { Rectangle().fill(SettingsTheme.accent).frame(width: 3) } }
        .contentShape(.rect)
        .onHover { inside in
            if inside { hovered = (edit, index) } else if hovered?.edit == edit, hovered?.line == index { hovered = nil }
        }
        .onTapGesture { pick(edit: edit, line: index) }
        .help(onComment == nil ? "" : "Click to comment on this line; shift-click to take in several")
    }

    /// A click starts a selection on the line; a shift-click in the same
    /// change stretches it to the line.
    private func pick(edit: Int, line: Int) {
        guard onComment != nil else { return }
        if NSEvent.modifierFlags.contains(.shift), let sel = selection, sel.edit == edit {
            selection = (edit, min(sel.lines.lowerBound, line)...max(sel.lines.upperBound, line))
        } else {
            selection = (edit, line...line)
        }
    }

    // MARK: - A comment in the review, under its lines

    private func note(_ c: ReviewComment, edit: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                KindTag(kind: c.kind)
                Text([DiffReview.lines(c.lines), "in your review"].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Edit") { reopen(c, in: edit) }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                    .help("Take it out of the review and open it here again")
                Button("Remove") { onTakeBack(c) }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text(c.text).font(.system(size: 12)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsTheme.page, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        .padding(.leading, 62).padding(.trailing, 10).padding(.top, 4).padding(.bottom, 6)
    }

    /// Edit: out of the review, and the box open on its lines with its words.
    private func reopen(_ c: ReviewComment, in edit: Int) {
        guard let anchor = c.anchor else { return }
        onTakeBack(c)
        kind = c.kind
        text = c.text
        selection = (edit, anchor.indices)
        typing = true
    }

    // MARK: - The comment box

    /// The comment's box under the lines: what kind, what to say, then Add to review or Send now.
    private func box(_ edit: ToolRecord, lines: ClosedRange<Int>) -> some View {
        let span = DiffReview.span(edit.diff, selected: lines)
        let place = DiffReview.lines(span.lines) ?? "\(lines.count) line\(lines.count == 1 ? "" : "s")"
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            CommentKindRow(kind: $kind, place: place, monospacedPlace: true)
            TextField(Self.prompt(kind), text: $text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(3...8).font(.system(size: 12.5))
                .focused($typing)
                .onKeyPress(.escape) { cancel(); return .handled }
            CommentActions(canSend: !empty, sendHelp: "Sends this one comment to the session now",
                           onCancel: { cancel() }, onAdd: { finish(edit, lines: lines, sendNow: false) },
                           onSend: { finish(edit, lines: lines, sendNow: true) }) { compact in
                Button {
                    let block = DiffReview.suggestion(edit.diff, selected: lines)
                    text = text.isEmpty ? block : text + "\n" + block
                    typing = true
                } label: {
                    if compact { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                    else { Label("Suggest code", systemImage: "chevron.left.forwardslash.chevron.right") }
                }
                .buttonStyle(InspectorButtonStyle(tone: .plain, height: 24, size: 11.5, ink: .secondary))
                .help("Suggest code: puts the lines as they read now in a suggestion block, to change into what you want")
                .accessibilityLabel("Suggest code")
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.accent, lineWidth: 1.5))
        .shadow(color: Color(red: 30 / 255, green: 20 / 255, blue: 70 / 255).opacity(0.12), radius: 11, y: 8)
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
        .transition(.opacity)
        .onAppear { typing = true }
    }

    private func cancel() { selection = nil; text = "" }

    private func finish(_ edit: ToolRecord, lines: ClosedRange<Int>, sendNow: Bool) {
        let span = DiffReview.span(edit.diff, selected: lines)
        onComment?(ReviewComment(path: path, lines: span.lines, excerpt: span.excerpt, kind: kind,
                                 text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                 anchor: sendNow ? nil : .init(edit: edit.id, indices: lines)), sendNow)
        selection = nil
        text = ""
    }

    nonisolated static func prompt(_ kind: ReviewComment.Kind) -> String {
        switch kind {
        case .fix: "What should change here?"
        case .question: "What do you want to know?"
        case .nit: "A small thing, if it's cheap"
        case .explain: "What should it explain?"
        }
    }
}

/// A comment's kind as a tag: FIX in the accent, ASK in the question's cyan, the rest grey.
struct KindTag: View {
    let kind: ReviewComment.Kind
    var body: some View {
        switch kind {
        case .fix: InspectorPill(text: kind.tag, fill: SettingsTheme.accent.opacity(0.13), ink: SettingsTheme.accent)
        case .question: InspectorPill(text: kind.tag, fill: InspectorInk.state(.question).opacity(0.15), ink: InspectorInk.question)
        case .nit, .explain: InspectorPill(text: kind.tag, fill: Color.primary.opacity(0.06), ink: .secondary)
        }
    }
}

/// The review gathered so far: each comment on one line, where to send it
/// (four rows, the chosen one marked), Send review and Discard. With a plan
/// waiting on you, its two answers lead: revise it, or approve with these.
struct ReviewTrayView: View {
    @Environment(ReviewTray.self) private var reviewTray
    /// Where the review goes: a plan's answer, or one of the destinations.
    enum Choice: Hashable { case revise, approve, to(ReviewDestination) }

    let session: AgentSession
    let comments: [ReviewComment]
    var plan: AgentApproval? = nil
    let onSend: (Choice) -> Void
    @State private var picked: Choice?
    private var destination: Choice { picked ?? (plan != nil ? .revise : .to(.now)) }
    @State private var confirmingDiscard = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Your review").font(.system(size: 13, weight: .semibold))
                Text(DiffReview.summary(comments)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button("Discard") { confirmingDiscard = true }.buttonStyle(.plain)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(comments) { c in
                        HStack(spacing: 8) {
                            KindTag(kind: c.kind)
                            Text(c.place).font(.system(size: 11, design: .monospaced)).foregroundStyle(SettingsTheme.accent)
                                .lineLimit(1).fixedSize()
                            Text(c.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button { reviewTray.remove(c.id, for: session.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                                    .frame(width: 16, height: 16).contentShape(.rect)
                            }
                            .buttonStyle(.plain).help("Take it out of the review")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 110)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if plan != nil {
                // The plan's two answers, side by side, as the study's plan window draws them.
                HStack(spacing: 6) {
                    Button(Self.sendLabel(.approve)) { onSend(.approve) }
                        .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                        .help("Leaves plan mode; your comments go in as build notes")
                    Spacer(minLength: 4)
                    Button(Self.sendLabel(.revise)) { onSend(.revise) }
                        .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28))
                        .help("Stays in plan mode; Claude rewrites the plan with your review")
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            } else {
            VStack(spacing: 0) {
                if plan != nil {
                    Text("The plan is waiting on you").font(.system(size: 11, weight: .semibold)).foregroundStyle(InspectorInk.approval)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 2)
                    choiceRow(.revise, symbol: "doc.text", label: "Revise the plan", detail: "Stays in plan mode; Claude rewrites the file as a new version")
                    choiceRow(.approve, symbol: "checkmark", label: "Approve with these comments", detail: "Leaves plan mode; comments go in as build notes")
                    Divider().padding(.horizontal, 12).padding(.vertical, 4)
                }
                ForEach(ReviewDestination.offered(for: session.kind).filter { plan == nil || $0 != .now }, id: \.self) { d in
                    choiceRow(.to(d), symbol: d.symbol, label: d.label,
                              detail: plan != nil && d == .nextTurn ? "For notes and reports, not a pending plan" : d.detail)
                }
            }
            .padding(.vertical, 6)
            .animation(Motion.select(reduceMotion), value: destination)
            Divider()
            HStack(spacing: 8) {
                if session.kind == .codex {
                    Text("Codex: no subagents, so the third row is hidden").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(Self.sendLabel(destination)) { onSend(destination) }
                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 26))
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
        .background(.background)
        .overlay(alignment: .top) { Divider() }
        .confirmationDialog("Discard \(DiffReview.summary(comments))?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) { reviewTray.clear(session.id) }
        }
    }

    /// The send button's words for the choice.
    nonisolated static func sendLabel(_ choice: Choice) -> String {
        switch choice {
        case .revise: "Send review · keep planning"
        case .approve: "Approve with comments"
        case .to: "Send review"
        }
    }

    private func choiceRow(_ d: Choice, symbol: String, label: String, detail: String) -> some View {
        let on = destination == d
        return Button { picked = d } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 14))
                    .foregroundStyle(on ? SettingsTheme.accent : Color.secondary)
                    .frame(width: 18).padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(.primary)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if on {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(SettingsTheme.accent)
                        .padding(.top, 1)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(on ? SettingsTheme.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The comment box's first row, on the diff and on a doc alike: the four
/// kinds, then where the comment points. Short of room the kinds drop their
/// words (the symbol stays, its name in help and VoiceOver) and the place
/// truncates, so the box never pushes the inspector wider than it is.
struct CommentKindRow: View {
    @Binding var kind: ReviewComment.Kind
    let place: String
    var monospacedPlace = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(labels: true)
            row(labels: false)
        }
        .animation(Motion.select(reduceMotion), value: kind)
    }

    private func row(labels: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(ReviewComment.Kind.allCases, id: \.self) { k in chip(k, label: labels) }
            Spacer(minLength: 4)
            Text(place).font(.system(size: 11, design: monospacedPlace ? .monospaced : .default)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                // Without room it gives way first: it is said again in the box's help.
                .layoutPriority(labels ? 0 : -1)
                .help(place)
        }
    }

    private func chip(_ k: ReviewComment.Kind, label: Bool) -> some View {
        let on = kind == k
        return Button { kind = k } label: {
            HStack(spacing: 5) {
                Image(systemName: k.symbol).font(.system(size: 10, weight: .medium))
                if label { Text(k.label) }
            }
            .font(.system(size: 11.5, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? SettingsTheme.accent : Color.secondary)
            .padding(.horizontal, label ? 9 : 7).frame(height: 24)
            .background(on ? SettingsTheme.accent.opacity(0.13) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(k.label)
        .accessibilityLabel(k.label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The comment box's last row: what the box offers first (Suggest code on
/// the diff), then Cancel, Add to review ⌘↩ and Send now. Short of room,
/// Cancel goes first (esc still closes the box), then the keycap.
struct CommentActions<Leading: View>: View {
    let canSend: Bool
    let sendHelp: String
    let onCancel: () -> Void
    let onAdd: () -> Void
    let onSend: () -> Void
    /// Given whether the row is short of room.
    @ViewBuilder var leading: (_ compact: Bool) -> Leading

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(cancel: true, keycap: true, compact: false)
            row(cancel: false, keycap: true, compact: true)
            row(cancel: false, keycap: false, compact: true)
        }
    }

    private func row(cancel: Bool, keycap: Bool, compact: Bool) -> some View {
        HStack(spacing: 6) {
            leading(compact)
            Spacer(minLength: 4)
            if cancel {
                Button("Cancel", action: onCancel)
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 26, size: 12, ink: .secondary))
                    .help("Close the box (esc)")
            }
            Button(action: onAdd) { HStack(spacing: 6) { Text("Add to review"); if keycap { InspectorKeycap(keys: "⌘↩") } } }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 26))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help("Add to review (⌘↩)")
            Button("Send now", action: onSend)
                .buttonStyle(InspectorButtonStyle(tone: .primary, height: 26))
                .disabled(!canSend)
                .help(sendHelp)
        }
    }
}

extension CommentActions where Leading == EmptyView {
    init(canSend: Bool, sendHelp: String, onCancel: @escaping () -> Void, onAdd: @escaping () -> Void, onSend: @escaping () -> Void) {
        self.init(canSend: canSend, sendHelp: sendHelp, onCancel: onCancel, onAdd: onAdd, onSend: onSend, leading: { _ in EmptyView() })
    }
}
