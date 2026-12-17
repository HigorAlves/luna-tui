import SwiftUI
import LunaDesign

/// The index the results read, built again only when the list of sessions
/// changes (`SessionSearch.signature`), never per streamed piece; off the main actor.
@MainActor
@Observable
final class SessionSearchModel {
    private(set) var index: SessionSearch.Index?
    @ObservationIgnored private var signature: [String] = []
    @ObservationIgnored private var building: Task<Void, Never>?

    func refresh(open: [AgentSession], previous: [SavedSession], outside: [SessionSearch.Entry]) {
        let sig = SessionSearch.signature(open: open, previous: previous, outside: outside.count)
        guard sig != signature else { return }
        signature = sig
        let entries = SessionSearch.entries(open: open, previous: previous) + outside
        building?.cancel()
        building = Task { [weak self] in
            let built = await SessionSearch.build(entries)
            guard !Task.isCancelled else { return }
            self?.index = built
        }
    }
}

/// Search every session's words (Labs: Session tools), in the detail pane, as
/// GxSidebar draws it: the headline, the tabs (All · Your prompts · Replies |
/// Open · Previous · Claude Code · terminal), a card per message with its
/// snippet. Open at it lands on the message; Restore brings a Previous one
/// back first; esc goes back to the session.
struct SessionSearchView: View {
    let query: String
    let model: SessionSearchModel
    /// What the index is built from: read here so a change rebuilds it.
    let open: [AgentSession]
    let previous: [SavedSession]
    var outside: [SessionSearch.Entry] = []
    var onOpen: (SessionSearch.Hit) -> Void
    var onRestore: (SessionSearch.Hit) -> Void
    var onContinue: ((SessionSearch.Hit) -> Void)? = nil
    var onBack: () -> Void
    @State private var filter = SessionSearch.Filter()
    @Namespace private var underline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "“PostToolUse” in 9 sessions", then "· 31 messages".
    nonisolated static func headline(query: String, sessions: Int) -> String {
        "“\(query.trimmingCharacters(in: .whitespaces))” in \(sessions) session\(sessions == 1 ? "" : "s")"
    }

    nonisolated static func messagesLine(_ n: Int) -> String { "· \(n) message\(n == 1 ? "" : "s")" }

    /// A place's tab.
    nonisolated static func placeLabel(_ p: SessionSearch.Place) -> String {
        switch p {
        case .open: "Open"
        case .previous: "Previous"
        case .outside: "Claude Code · terminal"
        }
    }

    /// "luna-notch · today 10:16 · reply", "luna-notch · 12 Nov · your prompt · #M3".
    nonisolated static func meta(_ h: SessionSearch.Hit, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        f.dateFormat = calendar.isDate(h.at, inSameDayAs: now) ? "'today' HH:mm" : "d MMM"
        var parts = [h.place == .outside && !h.source.isEmpty ? h.source : URL(fileURLWithPath: h.folder).lastPathComponent,
                     f.string(from: h.at), h.role == .prompt ? "your prompt" : "reply"]
        if h.role == .prompt, let n = h.number { parts.append(MessageNumbers.label(n)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let results = model.index?.search(query, filter: filter) ?? SessionSearch.Results()
        VStack(spacing: 0) {
            WindowBand {
                Text(Self.headline(query: query, sessions: results.sessions)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(Self.messagesLine(results.counts.all)).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            } trailing: {
                Button("Back", action: onBack).buttonStyle(InspectorButtonStyle(tone: .grey))
                    .keyboardShortcut(.cancelAction)
                    .help("Back to the session (esc)")
            }
            tabs(results)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(results.hits) { card($0) }
                    Text("Searched on this Mac: Luna's saved sessions, Previous, and the transcripts Claude Code and Codex keep. Nothing is sent anywhere.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 4)
                }
                .padding(.horizontal, 28).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay {
                if model.index != nil, results.hits.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .onAppear { model.refresh(open: open, previous: previous, outside: outside) }
        .onChange(of: SessionSearch.signature(open: open, previous: previous, outside: outside.count)) { _, _ in
            model.refresh(open: open, previous: previous, outside: outside)
        }
    }

    private func tabs(_ r: SessionSearch.Results) -> some View {
        HStack(spacing: 18) {
            roleTab("All", .all, r.counts.all)
            roleTab("Your prompts", .prompts, r.counts.prompts)
            roleTab("Replies", .replies, r.counts.replies)
            Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 16)
            ForEach(SessionSearch.Place.allCases, id: \.self) { p in
                Button {
                    withAnimation(Motion.select(reduceMotion)) { filter.place = filter.place == p ? nil : p }
                } label: {
                    Text(Self.placeLabel(p))
                        .font(.system(size: 12, weight: filter.place == p ? .semibold : .regular))
                        .foregroundStyle(filter.place == p ? Color.primary : Color.secondary)
                        .frame(height: 36)
                        .overlay(alignment: .bottom) {
                            if filter.place == p { Rectangle().fill(SettingsTheme.accent).frame(height: 2) }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }

    private func roleTab(_ title: String, _ role: SessionSearch.RoleFilter, _ n: Int) -> some View {
        Button {
            withAnimation(Motion.select(reduceMotion)) { filter.role = role }
        } label: {
            InspectorTabLabel(title: title, count: n, on: filter.role == role, underline: underline)
        }
        .buttonStyle(.plain)
    }

    private func card(_ h: SessionSearch.Hit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(h.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(Self.meta(h, now: Date())).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                switch h.place {
                case .open:
                    Button("Open at it") { onOpen(h) }.buttonStyle(InspectorButtonStyle(tone: .grey))
                case .previous:
                    Text("Previous").font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Restore") { onRestore(h) }.buttonStyle(InspectorButtonStyle(tone: .grey))
                case .outside:
                    Text("Not started in Luna").font(.system(size: 11)).foregroundStyle(.secondary)
                    if let onContinue {
                        Button("Continue in Luna") { onContinue(h) }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    }
                }
            }
            Self.marked(h.snippet, marks: h.marks)
                .font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    /// The snippet with its matches marked, as find marks them.
    nonisolated static func marked(_ text: String, marks: [Range<Int>]) -> Text {
        var out = AttributedString()
        let chars = Array(text)
        var at = 0
        for m in marks where m.lowerBound >= at && m.upperBound <= chars.count {
            out += AttributedString(String(chars[at..<m.lowerBound]))
            var hit = AttributedString(String(chars[m]))
            hit.backgroundColor = FindHighlight.tint
            out += hit
            at = m.upperBound
        }
        out += AttributedString(String(chars[min(at, chars.count)...]))
        return Text(out)
    }
}
