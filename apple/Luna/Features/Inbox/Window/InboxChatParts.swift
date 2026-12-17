import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

// The pieces the Inbox's chat tabs share (Slack's `InboxSlackView`, Teams'
// `InboxTeamsView`), as the Inbox study draws both: the author's tile, the
// priority's badge, the clock pill, a group's heading, a list row, a
// message, the reply box, the foot, the offline card, the Undo toast. Each
// takes its words and its actions from its tab; none decides or sends.

/// The author's tile: square, 6 pt corners, initials in white.
struct ChatAvatar: View {
    let initials: String
    let hex: String
    var size: CGFloat = 24

    var body: some View {
        Text(initials).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: hex), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// P0 solid red, P1 red tint, P2 grey, P3 fainter.
struct ChatPriorityBadge: View {
    let badge: InboxChat.Badge

    var body: some View {
        let red = Color(hex: BotState.error.hex)
        let (fill, ink): (Color, Color) = switch badge.style {
        case .solid: (red, .white)
        case .tint: (red.opacity(0.15), InspectorInk.removed)
        case .grey: (Color.primary.opacity(0.07), GitInk.strong)
        case .faint: (Color.primary.opacity(0.04), Color.secondary)
        }
        Text(badge.label).font(.system(size: 10, weight: .bold))
            .foregroundStyle(ink)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// "12 m over" on red, "due in 6 m" on amber, "in 41 m" on grey, quiet words with no pill.
struct ChatClockPill: View {
    let clock: InboxChat.Clock

    var body: some View {
        switch clock.tone {
        case .quiet:
            Text(clock.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        case .over, .soon, .due:
            let (fill, ink): (Color, Color) = switch clock.tone {
            case .over: (Color(hex: BotState.error.hex).opacity(0.15), InspectorInk.removed)
            case .soon: (Color(hex: BotState.approval.hex).opacity(0.16), InspectorInk.approval)
            default: (Color.primary.opacity(0.05), GitInk.strong)
            }
            Text(clock.text).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(ink)
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(fill, in: Capsule())
        }
    }
}

/// A group's heading: "Needs a reply", or the settled one that folds.
struct ChatGroupHeader: View {
    let title: String
    var detail: String? = nil
    var folds = false
    var open = true
    var help = ""
    var onToggle: () -> Void = {}

    var body: some View {
        let label = HStack(spacing: 4) {
            if folds {
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            Text(title).fontWeight(.semibold)
            if let d = detail { Text(d).fontWeight(.regular) }
        }
        .font(.system(size: 11))
        .foregroundStyle(folds ? GitInk.faint : Color.secondary)
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
        if folds {
            Button(action: onToggle) { label.contentShape(.rect) }
                .buttonStyle(.plain)
                .help(help)
        } else {
            label
        }
    }
}

/// A list row: the tile; the badge, the author, what follows them, the
/// clock; what goes under that line (Teams' kind chip); the one line.
struct ChatListRow<Head: View, Under: View>: View {
    let initials: String
    let avatarHex: String
    let badge: InboxChat.Badge?
    let author: String
    let clock: InboxChat.Clock?
    let text: String
    let on: Bool
    var textTop: CGFloat = 0
    let onPick: () -> Void
    @ViewBuilder var head: () -> Head
    @ViewBuilder var under: () -> Under
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ChatAvatar(initials: initials, hex: avatarHex)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let b = badge { ChatPriorityBadge(badge: b) }
                    Text(author).fontWeight(.semibold).lineLimit(1)
                    head()
                    Spacer(minLength: 6)
                    if let c = clock { ChatClockPill(clock: c) }
                }
                under()
                Text(text).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(on ? Color.primary : GitInk.strong)
                    .padding(.top, textTop)
            }
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 9).padding(.horizontal, 10)
        .background(on ? SettingsTheme.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(.rect)
        .onTapGesture(perform: onPick)
        .animation(Motion.press(reduceMotion), value: on)
    }
}

/// A message in the thread: the tile, the name, its time and what follows
/// (a flag), then what it says.
struct ChatMessageRow<Tail: View, Content: View>: View {
    let initials: String
    let avatarHex: String
    let name: String
    let time: String
    @ViewBuilder var tail: () -> Tail
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ChatAvatar(initials: initials, hex: avatarHex)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).fontWeight(.semibold)
                    Text(time).font(.system(size: 11)).foregroundStyle(.secondary)
                    tail()
                }
                content()
            }
        }
        .font(.system(size: 12.5))
    }
}

/// The reply box: the suggestion's line when the model wrote one, the field,
/// the send's problem, the line saying when it sends, what else the tab
/// offers (Slack's Nudge), and the primary. Sends only from its click, or ⌘↩
/// typed in the field itself (`InboxChat.sendsOnKey`): never a window-wide
/// shortcut, so a row picked with the model's draft in its box is never
/// posted by a ⌘↩ pressed anywhere else.
struct ChatReplyBox<Extra: View>: View {
    @Binding var text: String
    let placeholder: String
    let line: String
    let sendLabel: String
    let sending: Bool
    let blocker: String?
    let sendHelp: String
    var problem: String? = nil
    var suggested = false
    var suggestedBy = "Apple's model on this Mac"
    var onClearSuggestion: () -> Void = {}
    var focused: FocusState<Bool>.Binding
    /// The pane's count of Reply asks: a rise is the user's own ask for the box (`InboxChat.takesCursor`).
    var asks = 0
    let onSend: () -> Void
    @ViewBuilder var extra: () -> Extra
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var seenAsks = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if suggested {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 10))
                    Text("A suggestion from \(suggestedBy): edit it, or clear it")
                    Spacer(minLength: 6)
                    Button("Clear", action: onClearSuggestion).buttonStyle(InspectorButtonStyle(tone: .plain, height: 20, size: 11))
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            // The prompt is drawn here, in the study's faint ink: AppKit draws a
            // field's own placeholder in its own colour, which read as typed text.
            TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...6)
                .focused(focused)
                .onAppear { seenAsks = asks }
                // The box takes the cursor from the user alone: AppKit's first focus when the window shows
                // would swallow the list's keys (j, k, letters), so one that nobody asked for is handed back.
                .onChange(of: focused.wrappedValue) { _, now in
                    let asked = asks != seenAsks
                    seenAsks = asks
                    let event = NSApp.currentEvent
                    // 48 is Tab's key code, with or without ⇧: the keyboard moving focus here.
                    let tab = event?.type == .keyDown && event?.keyCode == 48
                    if now, !InboxChat.takesCursor(asked: asked, click: event?.type == .leftMouseDown, tab: tab) {
                        focused.wrappedValue = false
                    }
                }
                .background(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder).font(.system(size: 12.5)).foregroundStyle(GitInk.faint).lineLimit(1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(placeholder)
                .onKeyPress(.escape) { focused.wrappedValue = false; return .handled }
                .onKeyPress(.return, phases: .down) { press in
                    guard InboxChat.sendsOnKey(command: press.modifiers.contains(.command), fieldFocused: focused.wrappedValue,
                                               blocker: blocker) else {
                        // ⌘↩ with nothing to send is still the box's: it never reaches the window.
                        return press.modifiers.contains(.command) ? .handled : .ignored
                    }
                    onSend()
                    return .handled
                }
            if let p = problem {
                Text(p).font(.system(size: 11)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(line).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 6)
                extra()
                Button(action: onSend) {
                    HStack(spacing: 6) {
                        Text(sending ? "Sending…" : sendLabel)
                        if focused.wrappedValue { InspectorKeycap(keys: "⌘↩", onAccent: true) }
                    }
                }
                .buttonStyle(InspectorButtonStyle(tone: .primary, height: 26))
                .disabled(blocker != nil)
                .help(blocker ?? sendHelp)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(focused.wrappedValue ? SettingsTheme.accent : Color.primary.opacity(0.14), lineWidth: focused.wrappedValue ? 1.5 : 1))
        .contentShape(.rect)
        .onTapGesture { focused.wrappedValue = true }
        .animation(Motion.press(reduceMotion), value: focused.wrappedValue)
    }
}

/// The foot: Make a ticket (or Open ticket) with its line, Snooze ⌄ and Done.
struct ChatFoot: View {
    let ticket: InboxChat.Ticket
    /// Why no ticket can be made of it now.
    var makeOff: String? = nil
    let makeHelp: String
    let openHelp: String
    @Binding var snoozing: Bool
    let doneHelp: String
    let onMake: () -> Void
    let onOpen: (UUID) -> Void
    let onSnooze: (Date) -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            switch ticket {
            case .make(let line):
                Button(action: onMake) { Label("Make a ticket", systemImage: "tray.and.arrow.down") }
                    .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 28))
                    .disabled(makeOff != nil)
                    .help(makeOff.map { "Off: \($0)" } ?? makeHelp)
                Text(makeOff.map { "Off: \($0)" } ?? line).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            case .open(let id, let line):
                Button { onOpen(id) } label: { Label("Open ticket", systemImage: "rectangle.portrait.on.rectangle.portrait") }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                    .help(openHelp)
                Text(line).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { snoozing.toggle() } label: {
                HStack(spacing: 4) {
                    Text("Snooze")
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
                }
            }
            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
            .help("Out of the list until then (S)")
            .popover(isPresented: $snoozing, arrowEdge: .top) {
                let rows = InboxChat.snoozeRows(now: Date())
                PopoverList(title: "Snooze until", rows: rows.map { PopoverListRow(id: $0.id, title: $0.title, detail: $0.detail) },
                            chosen: nil, width: 240) { picked in
                    if let r = rows.first(where: { $0.id == picked }) { onSnooze(r.until) }
                }
            }
            Button("Done", action: onDone)
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                .help(doneHelp)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }
}

/// "<Tool> can't be read": the engine's reason and what fixes it, in Git's and Jira's voice.
struct ChatOfflineCard: View {
    let title: String
    let line: String
    let hint: String
    let settingsLabel: String
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(InspectorInk.approval)
                Text(title).font(.system(size: 12.5, weight: .semibold))
            }
            Text(line).font(.system(size: 12)).foregroundStyle(GitInk.strong)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text(hint).font(.system(size: 12)).foregroundStyle(GitInk.faint).fixedSize(horizontal: false, vertical: true)
            Button(settingsLabel, action: openSettings)
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
        }
        .inspectorCard(padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
    }
}

/// A quiet line in the list: reading, nothing there, waiting on an admin.
struct ChatListNote: View {
    let symbol: String?
    let text: String
    var progress = false
    /// A glyph with no meaning's colour: waiting on someone, not done.
    var quietSymbol: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if progress { ProgressView().controlSize(.small) }
            if let symbol { Image(systemName: symbol).foregroundStyle(InspectorInk.added) }
            if let quietSymbol { Image(systemName: quietSymbol).foregroundStyle(.secondary) }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12.5)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 8)
    }
}

/// The thread pane before a row is picked.
struct ChatPickPrompt: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(.tertiary)
            Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Done: Mika Kato in #incidents" with Undo, for a moment.
struct ChatUndoToast: View {
    let line: String
    let count: Int
    let onUndo: () -> Void
    let onExpire: (Int) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(line).font(.system(size: 12)).lineLimit(1)
            Button("Undo", action: onUndo).buttonStyle(InspectorButtonStyle(tone: .tinted, height: 24))
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
        .background(WindowChrome.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.bottom, 64)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .task(id: count) {
            do { try await Task.sleep(for: .seconds(6)); onExpire(count) } catch {}
        }
    }
}

/// The thread's head: the badge, where it is (and what kind), Open in ↗; why its priority.
struct ChatThreadHeader: View {
    let badge: InboxChat.Badge?
    let title: String
    var meta: String? = nil
    let openLabel: String
    let openHelp: String
    var canOpen = true
    let why: String?
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let b = badge { ChatPriorityBadge(badge: b) }
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let meta { Text(meta).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 8)
                Button(action: onOpen) {
                    HStack(spacing: 3) {
                        Text(openLabel)
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!canOpen)
                .help(openHelp)
            }
            if let why {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").font(.system(size: 10))
                    Text(why).lineLimit(2)
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }
}
