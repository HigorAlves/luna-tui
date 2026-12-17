import SwiftUI
import BuddyEngine
import LunaDesign

/// An integration's card: its mark and name, a way out to its own site, and
/// three rows that each open their item. Vercel's, for now
/// (docs/design/island/island-redesign.html, "Integrations").
struct IntegrationDetailView: View {
    var state: IslandState

    var body: some View {
        Group {
            if let integration = state.openedIntegration {
                IntegrationCard(integration: integration, kind: state.integrationKind(integration),
                                content: state.integrationContent(integration),
                                back: { state.open(.home) },
                                setUp: { state.openSettings(at: SettingsPane(integration: integration)) })
            }
        }
        .padding(.leading, IslandConst.contentLeading - 10)
    }
}

/// The card itself, drawn from values only.
struct IntegrationCard: View {
    let integration: Integration
    let kind: String
    let content: IntegrationFeed.Content
    let back: () -> Void
    let setUp: () -> Void

    var body: some View {
        CardBackground(wash: nil) {
            VStack(alignment: .leading, spacing: 3) {
                header(integration)
                body(integration)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func header(_ i: Integration) -> some View {
        HStack(spacing: 7) {
            Button { back() } label: {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            BrandTile(integration: i, size: 18)
            Text(i.displayName).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: "#F3F7FC"))
            Text(kind).font(.system(size: 11)).foregroundStyle(Color(hex: IslandStyle.quietHex)).lineLimit(1)
            Spacer(minLength: 4)
            Button { NSWorkspace.shared.open(i.dashboardURL) } label: {
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(hex: IslandStyle.quietHex))
            }
            .buttonStyle(.plain)
            .help("Open \(i.displayName)")
        }
    }

    @ViewBuilder private func body(_ i: Integration) -> some View {
        switch content {
        case .notConfigured:
            note("\(i.displayName) needs its key.") {
                Button("Set up…", action: setUp)
            }
        case .loading:
            note("Loading…")
        case .empty:
            note("Nothing yet.")
        case .error(let message):
            note(message, color: BotState.error.hex)
        case .rows(let rows):
            VStack(spacing: 0) { ForEach(Array(rows.enumerated()), id: \.offset) { _, r in row(r) } }
        }
    }

    private func note(_ text: String, color: String = IslandStyle.quietHex, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 11.5)).foregroundStyle(Color(hex: color)).lineLimit(2)
            action().controlSize(.small)
        }
        .padding(.top, 6)
    }

    private func row(_ r: IntegrationRow) -> some View {
        Button { if let url = r.url { NSWorkspace.shared.open(url) } } label: {
            HStack(spacing: 7) {
                glyph(r.status)
                Text(r.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F3F7FC"))
                    .lineLimit(1)
                    .frame(maxWidth: 140, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Text(r.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: IslandStyle.quietHex))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(r.time).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Color(hex: "#6E7276"))
            }
            .frame(height: 21)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func glyph(_ s: IntegrationRow.Status) -> some View {
        switch s {
        case .ok: StateGlyph(state: .finished)
        case .working: GlyphSpinner(color: Color(hex: BotState.approval.hex)).frame(width: 13, height: 13)
        case .failed: StateGlyph(state: .error)
        case .quiet: StateGlyph(state: .idle)
        }
    }
}

extension IslandState {
    /// What an integration's card shows now.
    func integrationContent(_ i: Integration) -> IntegrationFeed.Content {
        switch i {
        case .vercel:
            return IntegrationFeed.content(configured: i.isConfigured, loaded: vercelLoaded, error: vercelError,
                                           rows: IntegrationFeed.rows(vercel: vercelVisibleDeployments))
        case .github:
            // GitHub has its own tab.
            return .empty
        }
    }

    /// The word beside the name: what the rows are.
    func integrationKind(_ i: Integration) -> String {
        switch i {
        case .vercel: "Deployments"
        case .github: "Pull requests"
        }
    }

    /// Vercel's deployments through the project filter (empty: every project).
    var vercelVisibleDeployments: [VercelDeployment] {
        vercelProjectFilter.isEmpty ? vercelDeployments : vercelDeployments.filter { vercelProjectFilter.contains($0.projectName) }
    }

    /// What the integrations Luna follows have to say on Home.
    func integrationNews(now: Date) -> [UpNext.News] {
        IntegrationFeed.news(vercel: activeIntegrations.contains(Integration.vercel.agentId) && Integration.vercel.isShown() ? vercelVisibleDeployments : [],
                             now: now)
    }
}
