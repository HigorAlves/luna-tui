import SwiftUI
import LunaDesign

/// What the session did while you were away (docs/notch/SESSION-ROADMAP.md §1.4),
/// above the first turn that ended unseen: the headline, the files with their
/// lines, how the tests came out, its last words and what waits on you. Drawn
/// on the study's card, its label in the accent's caps; it says, never acts.
struct AwaySummaryCard: View {
    let summary: AwaySummary

    static let filesShown = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(SettingsTheme.accent)
                Text("WHILE YOU WERE AWAY").font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(SettingsTheme.accent)
                Spacer(minLength: 8)
                if let tests = summary.testsPassed {
                    MentionPill(text: tests ? "Tests passed" : "Tests failing", tone: tests ? .done : .alarm)
                }
                if summary.waiting != nil { MentionPill(text: "Needs you", tone: .waiting) }
            }
            Text(summary.headline).font(.system(size: 13, weight: .semibold))
            if !summary.files.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(summary.files.prefix(Self.filesShown).enumerated()), id: \.offset) { _, f in
                        HStack(spacing: 8) {
                            Text("M").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(InspectorInk.approval)
                            Text(f.name).font(.system(size: 12)).lineLimit(1).help(f.path)
                            Spacer(minLength: 8)
                            Text("+\(f.added)").font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.added)
                            Text("−\(f.removed)").font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.removed)
                        }
                    }
                    if summary.files.count > Self.filesShown {
                        Text("\(summary.files.count - Self.filesShown) more in Changes").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            if let last = summary.lastWords {
                Text("“\(last)”").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            if let waiting = summary.waiting {
                Label(waiting, systemImage: "hand.raised").font(.system(size: 12, weight: .medium)).foregroundStyle(InspectorInk.approval)
            }
        }
        .padding(12)
        .frame(maxWidth: 560, alignment: .leading)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
