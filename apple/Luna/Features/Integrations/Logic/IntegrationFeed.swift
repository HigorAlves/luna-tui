import Foundation

/// One row of an integration's card.
struct IntegrationRow: Equatable {
    enum Status: Equatable { case ok, working, failed, quiet }
    let status: Status
    let title: String
    let detail: String
    let time: String
    let url: URL?
}

/// What Vercel shows in its card template,
/// and what they bring to Home's Up next (docs/design/island/island-redesign.html).
enum IntegrationFeed {

    /// What a card says right now.
    enum Content: Equatable { case notConfigured, loading, error(String), empty, rows([IntegrationRow]) }

    static let shown = 3

    static func content(configured: Bool, loaded: Bool, error: String?, rows: [IntegrationRow]) -> Content {
        guard configured else { return .notConfigured }
        // Rows already on screen stay; a later failed poll does not blank them.
        if !rows.isEmpty { return .rows(rows) }
        if let error { return .error(error) }
        return loaded ? .empty : .loading
    }

    // MARK: - Status

    static func vercelStatus(_ state: String) -> IntegrationRow.Status {
        switch state.uppercased() {
        case "READY": .ok
        case "ERROR": .failed
        case "CANCELED": .quiet
        default: .working   // BUILDING, QUEUED, INITIALIZING
        }
    }

    // MARK: - Rows

    static func rows(vercel: [VercelDeployment], now: Date = Date()) -> [IntegrationRow] {
        vercel.prefix(shown).map { d in
            IntegrationRow(status: vercelStatus(d.state), title: d.projectName,
                           detail: [d.commitMessage, d.branch].compactMap { $0 }.joined(separator: " · "),
                           time: d.createdAt.shortAgo(from: now),
                           url: URL(string: d.url.hasPrefix("http") ? d.url : "https://\(d.url)"))
        }
    }

    // MARK: - News for Up next

    /// What the integrations have to say on Home: a deploy running or just
    /// failed. Nothing otherwise.
    static func news(vercel: [VercelDeployment], now: Date = Date()) -> [UpNext.News] {
        var out: [UpNext.News] = []

        if let latest = vercel.first {
            let age = now.timeIntervalSince(latest.createdAt)
            switch vercelStatus(latest.state) {
            case .working where age < 30 * 60:
                out.append(.init(integration: .vercel, text: "Deploying \(latest.projectName)", detail: "Vercel"))
            case .failed where age < 2 * 3600:
                out.append(.init(integration: .vercel, text: "Deploy failed: \(latest.projectName)",
                                 detail: latest.createdAt.shortAgo(from: now)))
            default: break
            }
        }

        return out
    }
}
