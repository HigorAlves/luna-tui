import SwiftUI

/// Where a session changed course (Labs: Session tools), as the thread study draws it: a
/// centred divider with the marker's glyph, its words and its time.
struct MarkerRow: View {
    let markers: [AgentMessage]

    var body: some View {
        HStack(spacing: 10) {
            rule
            ForEach(Array(markers.enumerated()), id: \.element.id) { i, m in
                if i > 0 { Text("·") }
                Label(ThreadDetail.markerLine(m), systemImage: ThreadDetail.markerSymbol(m.markerKind))
                    .labelStyle(MarkerLabelStyle())
                    .lineLimit(1)
            }
            rule
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var rule: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).frame(minWidth: 16)
    }
}

private struct MarkerLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 10))
            configuration.title
        }
    }
}
