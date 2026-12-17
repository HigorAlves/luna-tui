import SwiftUI
import LunaDesign
import UniformTypeIdentifiers

/// One stage: the header with its count, the cards, quick add in Intake.
/// Done folds to a rail with the name on its side.
struct BoardColumnView<Card: View>: View {
    let id: String
    let name: String
    let symbol: String
    /// The machine's stage it is; nil for a group by something else.
    var stage: BoardStage? = nil
    var collapsed = false
    let tasks: [BoardTask]
    /// The header's line while a card is dragged over it: "Intake → Triage · starts it".
    let dragLine: String?
    let canReorder: Bool
    @Binding var quickAdd: String?
    let onQuickAdd: (String, Bool) -> Void
    let onDragStart: (UUID) -> Void
    /// A card dropped, before a card (nil: at the end); false when the machine's `moves` refused it.
    let onDrop: (UUID, UUID?) -> Bool
    let onTargeted: (Bool) -> Void
    let onCollapse: (Bool) -> Void
    /// A read-only group (by agent, priority, label): no quick add, no drops.
    var editable = true
    /// Wider than the rest: Today, focused.
    var width: CGFloat = BoardColumnView.width
    /// A template dragged from the sidebar, dropped here.
    var onDropTemplate: ((UUID) -> Void)? = nil

    @ViewBuilder let card: (BoardTask) -> Card

    /// The narrowest a column gets (the study's 150 pt); the board shares out the rest of its width.
    nonisolated static var width: CGFloat { 150 }
    nonisolated static var railWidth: CGFloat { 34 }

    /// A dragged template's id: the sidebar drags "template:<uuid>".
    nonisolated static func template(_ payload: String) -> UUID? {
        payload.hasPrefix("template:") ? UUID(uuidString: String(payload.dropFirst("template:".count))) : nil
    }

    /// Where a card dropped on a card goes: before it when the order is yours
    /// (or priority's, inside its level), else into the column, its order the view's.
    nonisolated static func before(_ target: UUID, canReorder: Bool) -> UUID? { canReorder ? target : nil }

    @State private var quickText = ""
    @FocusState private var quickFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if collapsed { rail } else { open }
    }

    private var rail: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 14))
                .foregroundStyle(stage == .done ? InspectorInk.added : Color.secondary)
            Text("\(name) · \(tasks.count)")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .fixedSize().rotationEffect(.degrees(90)).frame(width: 14, height: 120)
            Spacer()
        }
        .padding(.top, 22)
        .frame(width: Self.railWidth).frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { onCollapse(false) }
        // Folded, Done still takes a card: it completes it.
        .dropDestination(for: String.self) { items, _ in
            guard editable, let s = items.first, let id = UUID(uuidString: s) else { return false }
            return onDrop(id, nil)
        } isTargeted: { onTargeted($0) }
        .help("Show \(name)")
    }

    private var open: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(tasks) { t in
                        card(t)
                            .onDrag { onDragStart(t.id); return NSItemProvider(object: t.id.uuidString as NSString) }
                            .dropDestination(for: String.self) { items, _ in
                                guard let s = items.first else { return false }
                                if let tpl = Self.template(s) { onDropTemplate?(tpl); return onDropTemplate != nil }
                                guard editable, let id = UUID(uuidString: s) else { return false }
                                return onDrop(id, Self.before(t.id, canReorder: canReorder))
                            }
                    }
                    VStack(spacing: 0) { quickAddRow }.animation(Motion.pop(reduceMotion), value: quickAdd)
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        // Cards sit on the page, no tile behind the column; the whole column still takes a drop.
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard let s = items.first else { return false }
            if let tpl = Self.template(s) { onDropTemplate?(tpl); return onDropTemplate != nil }
            guard editable, let id = UUID(uuidString: s) else { return false }
            return onDrop(id, nil)
        } isTargeted: { onTargeted($0) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            titleRow
        }
        .padding(.horizontal, 4).padding(.bottom, 6)
        .animation(Motion.fade(reduceMotion), value: dragLine)
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            if let dragLine {
                Image(systemName: "arrow.right.circle").font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                Text(dragLine).font(.system(size: 11, weight: .semibold)).foregroundStyle(SettingsTheme.accent).lineLimit(1)
            } else {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                Text("\(tasks.count)").font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Color.secondary.opacity(0.85))
                    .help("\(tasks.count) cards")
            }
            Spacer(minLength: 0)
            if editable { headerActions }
        }
        .frame(height: 24)
    }

    private var headerActions: some View {
        HStack(spacing: 6) {
            if stage == .done {
                Button { onCollapse(true) } label: { Image(systemName: "sidebar.squares.right").font(.system(size: 11)) }
                    .buttonStyle(.borderless).help("Fold Done to a rail")
            }
        }
    }

    /// New tasks land in Intake.
    private var takesQuickAdd: Bool { editable && stage == .intake }

    @ViewBuilder private var quickAddRow: some View {
        if !takesQuickAdd {
            EmptyView()
        } else if quickAdd == id {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Task title", text: $quickText)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($quickFocused)
                    .onSubmit { submit(openSheet: false) }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        submit(openSheet: true); return .handled
                    }
                    .onKeyPress(.escape) { quickAdd = nil; quickText = ""; return .handled }
                Text("↩ create · ⇧↩ open the sheet · esc").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
            .padding(8)
            .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsTheme.accent))
            .onAppear { quickFocused = true }
        } else {
            Button { quickAdd = id } label: {
                Label("Add to Intake", systemImage: "plus").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).padding(.horizontal, 4).padding(.vertical, 4)
        }
    }

    private func submit(openSheet: Bool) {
        let title = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { quickAdd = nil; return }
        quickText = ""
        onQuickAdd(title, openSheet)
        if openSheet { quickAdd = nil }
    }
}
