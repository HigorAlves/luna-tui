import SwiftUI
import LunaDesign

/// "What each is good at" (`HarnessApple.dc.html` panel 4): the table behind
/// Learn more, from Apple's warning in Settings → Sessions → Start on this Mac and from the
/// question at Start. What Apple does well is said, not only what it can't.
enum HarnessStrengths {
    enum Tone: Equatable, Sendable {
        /// Green: good at it.
        case good
        /// Amber: it can, with care.
        case limited
        /// Grey: not for it.
        case no
        /// Plain text.
        case plain
    }

    struct Cell: Equatable, Sendable {
        let text: String
        let tone: Tone
    }

    struct Row: Identifiable, Equatable, Sendable {
        let job: String
        /// Claude, Codex, Apple.
        let cells: [Cell]
        var id: String { job }
    }

    nonisolated static let columns = ["Claude", "Codex", "Apple"]
    nonisolated static let title = "What each is good at"

    nonisolated static let rows: [Row] = {
        let good = Cell(text: "Good", tone: .good)
        let key = Cell(text: "Subscription or key", tone: .plain)
        return [
            Row(job: "Labels, estimates, a summary", cells: [good, good, good]),
            Row(job: "A small edit to one file", cells: [good, good, Cell(text: "Fine, check it", tone: .limited)]),
            Row(job: "A change across many files", cells: [good, good, Cell(text: "Not suited", tone: .no)]),
            Row(job: "Write a plan, then follow it", cells: [good, good, Cell(text: "Not suited", tone: .no)]),
            Row(job: "Review a pull request", cells: [good, good, Cell(text: "Small ones", tone: .limited)]),
            Row(job: "Works offline, nothing leaves the Mac", cells: [Cell(text: "No", tone: .no), Cell(text: "No", tone: .no), Cell(text: "Yes", tone: .good)]),
            Row(job: "Cost", cells: [key, key, Cell(text: "Free", tone: .good)]),
        ]
    }()
}

/// The table, drawn as the study's: the job in two shares, then a column each.
struct HarnessStrengthsTable: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                header("Job", job: true)
                ForEach(HarnessStrengths.columns, id: \.self) { header($0, job: false) }
            }
            .background(SettingsTheme.tile)
            ForEach(HarnessStrengths.rows) { row in
                Divider()
                HStack(spacing: 0) {
                    cell(Text(row.job), job: true)
                    ForEach(Array(row.cells.enumerated()), id: \.offset) { _, c in
                        cell(Text(c.text).foregroundStyle(ink(c.tone)), job: false)
                    }
                }
                // Every cell as tall as the row's tallest.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
        .background(SettingsTheme.card)
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(HarnessStrengths.title)
    }

    private func header(_ text: String, job: Bool) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(width: job ? 220 : 120, alignment: .leading)
    }

    private func cell(_ text: Text, job: Bool) -> some View {
        text.fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(width: job ? 220 : 120, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .leading)
    }

    private func ink(_ tone: HarnessStrengths.Tone) -> Color {
        switch tone {
        case .good: HarnessInk.green(scheme)
        case .limited: HarnessInk.amberText(scheme)
        case .no: .secondary
        case .plain: .primary
        }
    }
}

/// Learn more, as a popover or a sheet's content: the title and the table.
struct HarnessLearnMore: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(HarnessStrengths.title).font(.system(size: 13, weight: .semibold))
            HarnessStrengthsTable()
            Text("Apple Intelligence runs on this Mac with five file tools in the project's folder, and never runs a command.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 608)
    }
}

/// "Learn more", the link that opens the table in a popover.
struct HarnessLearnMoreLink: View {
    var label = "Learn more"
    @State private var open = false

    var body: some View {
        Button(label) { open.toggle() }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(SettingsTheme.accent)
            .popover(isPresented: $open, arrowEdge: .bottom) { HarnessLearnMore() }
            .help(HarnessStrengths.title)
    }
}
