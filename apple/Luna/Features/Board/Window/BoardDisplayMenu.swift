import SwiftUI
import LunaDesign

/// The header's Display, as the Luna UI Study's Filters page draws it:
/// Board | List, Group by, Order and Done shown (each opens the composer's
/// list), the runs and cost switches, and what cards show. Ours throughout,
/// in the accent, so it keeps its colour when the window isn't key; stages
/// can't be hidden, so it has no columns to hide.
struct BoardDisplayMenu: View {
    @Binding var view: BoardViewOptions
    @State private var open: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThemedSegments(segments: [ThemedSegment(id: BoardViewOptions.Layout.board, label: "Board", symbol: "rectangle.split.3x1"),
                                      ThemedSegment(id: BoardViewOptions.Layout.list, label: "List", symbol: "list.bullet")],
                           selection: $view.layout)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            row("Group by", value: view.groupBy.label, rows: BoardViewOptions.GroupBy.allCases.map { PopoverListRow(id: $0.rawValue, title: $0.label) },
                chosen: view.groupBy.rawValue) { view.groupBy = BoardViewOptions.GroupBy(rawValue: $0) ?? view.groupBy }
            row("Order", value: view.order.label, rows: BoardViewOptions.Order.allCases.map { PopoverListRow(id: $0.rawValue, title: $0.label) },
                chosen: view.order.rawValue) { view.order = BoardViewOptions.Order(rawValue: $0) ?? view.order }
            row("Done shown", value: view.doneWindow.label, rows: BoardViewOptions.DoneWindow.allCases.map { PopoverListRow(id: $0.rawValue, title: $0.label) },
                chosen: view.doneWindow.rawValue) { view.doneWindow = BoardViewOptions.DoneWindow(rawValue: $0) ?? view.doneWindow }
            rule
            Toggle("Runs on cards", isOn: $view.showRuns).toggleStyle(AccentSwitchStyle()).padding(.horizontal, 14).padding(.vertical, 7)
            Toggle("Cost", isOn: $view.showCost).toggleStyle(AccentSwitchStyle()).padding(.horizontal, 14).padding(.vertical, 7)
            rule
            Text("On cards").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 4)
            WrapLayout(spacing: 5) {
                ForEach(BoardViewOptions.allProperties, id: \.self) { p in property(p) }
            }
            .padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 8)
        }
        .font(.system(size: 12.5))
        .padding(.bottom, 6)
        .frame(width: 340)
    }

    /// "ID", "PR", or the property's name.
    nonisolated static func title(_ property: String) -> String {
        switch property {
        case "id": "ID"
        case "pr": "PR"
        default: property.capitalized
        }
    }

    private var rule: some View {
        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.horizontal, 14).padding(.vertical, 4)
    }

    private func row(_ title: String, value: String, rows: [PopoverListRow], chosen: String, pick: @escaping (String) -> Void) -> some View {
        let isOpen = open == title
        return Button { open = isOpen ? nil : title } label: {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Text(value)
                    Image(systemName: ComposerChip<EmptyView>.chevron(open: isOpen)).font(.system(size: 8, weight: .bold))
                }
                .font(.system(size: 12))
                .foregroundStyle(isOpen ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(get: { open == title }, set: { if !$0, open == title { open = nil } }), arrowEdge: .trailing) {
            PopoverList(title: title, rows: rows, chosen: chosen, width: 220) { id in pick(id); open = nil }
        }
    }

    private func property(_ p: String) -> some View {
        let on = view.properties.contains(p)
        return Button {
            if on { view.properties.remove(p) } else { view.properties.insert(p) }
        } label: {
            Text(Self.title(p))
                .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 9).frame(height: 24)
                .background(on ? SettingsTheme.accentWash : SettingsTheme.tile, in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
