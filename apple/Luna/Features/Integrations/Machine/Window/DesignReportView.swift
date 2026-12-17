#if !APPSTORE
import LunaMachine
import SwiftUI

/// The design reports: what is being read, then each report, whole. The machine keeps none of them.
struct DesignReportView: View {
    let window: MachineWindow

    var body: some View {
        let report = window.report
        VStack(alignment: .leading, spacing: 0) {
            MachineAwayCard(window: window, problem: nil, noun: "The reports", readAt: nil).padding(.horizontal, 14)
            MachineJobs(window: window, kinds: [.designSpec, .designAudit]).padding(.horizontal, 14)
            if window.ops.reports.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(window.ops.reports) { r in
                            Button { window.pick(r.id) } label: { Text(r.report.title).lineLimit(1) }
                                .buttonStyle(InspectorButtonStyle(tone: r.id == report?.id ? .tinted : .grey, height: 24, size: 11.5))
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
                .scrollIndicators(.never)
            }
            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(report.report.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                            Text([report.report.summary, report.repo?.label, report.link].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }
                        ForEach(report.report.sections) { section in
                            MachineCardBox(title: section.title, trailing: { Text("\(section.lines.count)") }) {
                                ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(line.text).font(.system(size: 12)).textSelection(.enabled)
                                        if let detail = line.detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(GitInk.strong).textSelection(.enabled) }
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Spacer()
                            Button("Put away") { window.ops.dismiss(report) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                            if let row = window.desk.shown.rows.first(where: { $0.id.scope == .design }) {
                                Button { window.desk.fire(row) } label: { HStack(spacing: 6) { Text("Make a ticket…"); InspectorKeycap(keys: row.keycap, onAccent: true) } }
                                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28)).disabled(!row.isOn).help(row.reason.map { "Off: \($0)" } ?? "Asks first, then makes it on the Harness's board")
                            }
                        }
                    }
                    .padding(16).frame(maxWidth: 860, alignment: .leading)
                }
            } else if window.ops.jobs.allSatisfy({ $0.isOver || ![.designSpec, .designAudit].contains($0.kind) }) {
                VStack(spacing: 8) {
                    Image(systemName: "paintbrush.pointed").font(.system(size: 20)).foregroundStyle(.tertiary)
                    Text("Read a Figma link into a spec, or audit a QA target.").font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
#endif
