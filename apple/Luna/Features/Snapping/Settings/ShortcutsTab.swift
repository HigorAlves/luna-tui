import SwiftUI
import LunaDesign

/// Settings → Snapping → Shortcuts: every command by group, each with a
/// recorder, laid out like Magnet's Commands screen — a thumbnail of each
/// size and its combination — minus its activation areas, which Luna does
/// not need: the drop target is the notch.
struct ShortcutsTab: View {
    @Bindable var service: SnapService
    @Environment(IslandState.self) private var island
    /// Why the last combination was refused: another command or a layout has it.
    @State private var conflict: String?

    /// The groups in the catalogue's order: the sizes, then Move & Size,
    /// the palette and the nine desks.
    nonisolated static let groups = SnapCommand.Group.allCases

    /// Who already uses `shortcut`, other than `hotkey`, by the name the
    /// list shows; nil when it is free. A combination is one command's or
    /// one layout's, never both (`GlobalHotkeyCenter` refuses the second),
    /// and never one of `others`: the island's shortcut, Writing's
    /// (`SnapService.otherShortcuts`).
    nonisolated static func owner(of shortcut: KeyboardShortcut, commands: [SnapCommand], layouts: [SnapLayout],
                                  others: [NamedShortcut] = [], except hotkey: SnapHotkey) -> String? {
        if let command = commands.first(where: { $0.shortcut == shortcut && hotkey != .command($0.id) }) {
            return command.label
        }
        if let layout = layouts.first(where: { $0.shortcut == shortcut && hotkey != .layout($0.id) }) {
            return layout.name
        }
        return others.first { $0.shortcut == shortcut }?.name
    }

    /// The line under a desk key: the desk it puts back, or, quietly, that
    /// there is none on it yet. Nil for every other command.
    nonisolated static func deskLine(_ id: SnapCommand.ID, desks: [DeskSummary]) -> String? {
        guard let slot = SnapCoordinator.deskNumber(id) else { return nil }
        return desks.first { $0.slot == slot }.map { "Puts back \($0.name)" } ?? "No desk on this key"
    }

    /// The glyph of a command that is not a size; nil for a size, which
    /// draws its frame on a screen in small instead.
    nonisolated static func symbol(for id: SnapCommand.ID) -> String? {
        switch id {
        case .restore:         "arrow.counterclockwise"
        case .palette:         "square.grid.2x2"
        case .park:            "tray.and.arrow.down"
        case .nextDisplay:     "arrow.right.to.line"
        case .previousDisplay: "arrow.left.to.line"
        case .larger:          "arrow.up.left.and.arrow.down.right"
        case .smaller:         "arrow.down.right.and.arrow.up.left"
        case .undo:            "arrow.uturn.backward"
        case .desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9:
            "rectangle.3.group"
        default:               nil
        }
    }

    private static func groupSymbol(_ group: SnapCommand.Group) -> String {
        switch group {
        case .halves:            "rectangle.split.2x1"
        case .quarters:          "rectangle.split.2x2"
        case .thirds:            "rectangle.split.3x1"
        case .twoThirds:         "rectangle.leadingthird.inset.filled"
        case .centerAndSidebars: "sidebar.squares.left"
        case .screen:            "macwindow"
        case .moveAndSize:       "arrow.up.and.down.and.arrow.left.and.right"
        case .palette:           "square.grid.2x2"
        case .desks:             "rectangle.3.group"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let conflict {
                Label(conflict, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 2)
            }
            ForEach(Self.groups, id: \.self) { group in
                SettingsSectionHeader(title: group.label, symbol: Self.groupSymbol(group))
                    .padding(.top, group == Self.groups.first ? 0 : 8)
                SettingsCard {
                    ForEach(service.commands.filter { $0.group == group }) { row(for: $0) }
                }
            }
            SettingsFootnote(text: "Click a shortcut, then press a new combination; it needs a modifier, and Esc gives up. Pressing a size's shortcut again does what Behaviour says.")
        }
        .disabled(!service.isEnabled)
    }

    private func row(for command: SnapCommand) -> some View {
        HStack(spacing: 10) {
            Group {
                if let symbol = Self.symbol(for: command.id) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } else {
                    TargetThumbnail(frame: command.target)
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(command.label).font(.system(size: 13))
                if let line = Self.deskLine(command.id, desks: service.desks?.desks ?? []) {
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let refused = service.refusedShortcuts[.command(command.id)] {
                    ShortcutRefusalLine(refusal: refused)
                }
            }
            Spacer(minLength: 12)
            SnapShortcutRecorder(shortcut: binding(for: command.id))
            Button {
                binding(for: command.id).wrappedValue = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .opacity(command.shortcut == nil ? 0 : 1)
            .help("Clear this shortcut")
            .accessibilityLabel("Clear \(command.label)'s shortcut")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 38)
    }

    /// Writes through to the service, which persists and rebinds. Refuses a
    /// combination another command or a layout owns and says which, rather
    /// than silently taking it away from the other.
    private func binding(for id: SnapCommand.ID) -> Binding<KeyboardShortcut?> {
        Binding(
            get: { service.commands.first { $0.id == id }?.shortcut },
            set: { new in
                if let new, let owner = Self.owner(of: new, commands: service.commands, layouts: service.layouts,
                                                   others: SnapService.otherShortcuts(of: island),
                                                   except: .command(id)) {
                    conflict = "\(owner) already uses \(new.display)"
                    return
                }
                conflict = nil
                guard let index = service.commands.firstIndex(where: { $0.id == id }) else { return }
                service.commands[index].shortcut = new
            }
        )
    }
}

// MARK: - Target thumbnail

/// A miniature of the screen with the command's target filled, so the list reads
/// at a glance — the same affordance Magnet's sidebar uses.
struct TargetThumbnail: View {
    let frame: GridFrame

    var body: some View {
        let bounds = CGRect(x: 0, y: 0, width: 22, height: 14)
        let rect = WindowGrid.rect(frame, in: bounds)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2)
                .stroke(Color.secondary.opacity(0.45), lineWidth: 1)
                .frame(width: bounds.width, height: bounds.height)
            RoundedRectangle(cornerRadius: 1)
                .fill(SettingsTheme.accent)
                .frame(width: max(2, rect.width), height: max(2, rect.height))
                .offset(x: rect.minX, y: rect.minY)
        }
        .frame(width: bounds.width, height: bounds.height)
        .accessibilityHidden(true)
    }
}

// MARK: - Refused

/// Under a shortcut's name: macOS or another app has it, so it does nothing.
struct ShortcutRefusalLine: View {
    let refusal: ShortcutRefusal

    var body: some View {
        Label(refusal.message, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Recorder

/// Records a snapping command's combination (`KeyCapture`: a modifier is
/// required, Escape gives up). While it listens every global shortcut is
/// held — the snapping keys, the island's, Writing's — so pressing one is
/// recorded, or refused as already used, rather than moving a window.
struct SnapShortcutRecorder: View {
    @Binding var shortcut: KeyboardShortcut?
    @State private var isRecording = false
    @State private var capture = KeyCapture()

    var body: some View {
        // A pill on the page's tile, as the cards' other tokens are; while it
        // listens, the accent's wash and edge, as the island's shortcut has it.
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: record) {
            Text(isRecording ? "Press keys…" : (shortcut?.display ?? "Not set"))
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(isRecording ? SettingsTheme.accent : shortcut == nil ? Color.secondary : Color.primary)
                .frame(minWidth: 58)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(isRecording ? SettingsTheme.accentWash : SettingsTheme.tile, in: shape)
                .overlay(shape.strokeBorder(isRecording ? SettingsTheme.accent : SettingsTheme.cardStroke,
                                            lineWidth: isRecording ? 1.5 : 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Recording shortcut" : "Shortcut \(shortcut?.display ?? "not set")")
        // Left mid-recording (another tab, the window closed): stop listening.
        .onDisappear {
            guard isRecording else { return }
            capture.stop()
            isRecording = false
        }
    }

    private func record() {
        guard !isRecording else { return }
        isRecording = true
        capture.start { combo in
            if let combo { shortcut = combo }
            isRecording = false
        }
    }
}
