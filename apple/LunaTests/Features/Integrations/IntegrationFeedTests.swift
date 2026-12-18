import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The integrations' one card template, and what each says on Home
/// (docs/design/island/island-redesign.html, "Integrations").
@Suite
struct IntegrationFeedTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Status

    /// Building and queued deployments used to show as a red "Error".
    @Test(arguments: [("READY", IntegrationRow.Status.ok), ("BUILDING", .working), ("QUEUED", .working),
                      ("INITIALIZING", .working), ("ERROR", .failed), ("CANCELED", .quiet)])
    func vercelStates(_ raw: String, _ status: IntegrationRow.Status) {
        #expect(IntegrationFeed.vercelStatus(raw) == status)
    }

    // MARK: - Rows

    @Test func threeRowsAtMost() {
        let d = (0..<5).map { VercelDeployment(id: "\($0)", projectName: "p\($0)", url: "p\($0).vercel.app", state: "READY",
                                               createdAt: now, commitMessage: "c\($0)", branch: "main") }
        let rows = IntegrationFeed.rows(vercel: d, now: now)
        #expect(rows.count == 3)
        #expect(rows[0].title == "p0" && rows[0].detail == "c0 · main")
        #expect(rows[0].url == URL(string: "https://p0.vercel.app"))
    }

    // MARK: - Card content

    @Test func aCardSaysWhereItIs() {
        #expect(IntegrationFeed.content(configured: false, loaded: false, error: nil, rows: []) == .notConfigured)
        #expect(IntegrationFeed.content(configured: true, loaded: false, error: nil, rows: []) == .loading)
        #expect(IntegrationFeed.content(configured: true, loaded: true, error: nil, rows: []) == .empty,
                "an empty poll says so instead of loading forever")
        #expect(IntegrationFeed.content(configured: true, loaded: true, error: "401", rows: []) == .error("401"))
        let r = [IntegrationRow(status: .ok, title: "t", detail: "d", time: "1m", url: nil)]
        #expect(IntegrationFeed.content(configured: true, loaded: true, error: "stale", rows: r) == .rows(r),
                "rows already loaded stay on screen")
    }

    // MARK: - News for Up next

    @Test func vercelHasNewsWhileDeployingOrJustAfterAFailure() {
        let building = VercelDeployment(id: "1", projectName: "luna-site", url: "u", state: "BUILDING",
                                        createdAt: now.addingTimeInterval(-60), commitMessage: nil, branch: nil)
        #expect(IntegrationFeed.news(vercel: [building], now: now).first?.text == "Deploying luna-site")
        let failed = VercelDeployment(id: "2", projectName: "gather-web", url: "u", state: "ERROR",
                                      createdAt: now.addingTimeInterval(-600), commitMessage: nil, branch: nil)
        #expect(IntegrationFeed.news(vercel: [failed], now: now).first?.text == "Deploy failed: gather-web")
        let ready = VercelDeployment(id: "3", projectName: "docs", url: "u", state: "READY",
                                     createdAt: now.addingTimeInterval(-60), commitMessage: nil, branch: nil)
        #expect(IntegrationFeed.news(vercel: [ready], now: now).isEmpty)
    }
}

/// Up next's integration lines open the integration's own card.
@MainActor
@Suite(.serialized, .tags(.process))
struct IntegrationCardOpeningTests {
    @Test func anIntegrationOpensItsCardUnderHome() {
        let state = IslandState.shared, saved = (state.view, state.openedIntegration)
        defer { state.setView(saved.0); state.openedIntegration = saved.1 }
        state.openIntegration(.vercel)
        #expect(state.view == .integration)
        #expect(state.openedIntegration == .vercel)
        #expect(IslandTab.of(.integration) == .home)
    }

    @Test func onlyFollowedIntegrationsBringNews() {
        let state = IslandState.shared
        let saved = (state.activeIntegrations, state.vercelDeployments, state.vercelProjectFilter)
        defer { (state.activeIntegrations, state.vercelDeployments, state.vercelProjectFilter) = saved }
        state.vercelProjectFilter = []
        state.vercelDeployments = [VercelDeployment(id: "1", projectName: "site", url: "u", state: "BUILDING",
                                                    createdAt: Date(), commitMessage: nil, branch: nil)]
        state.activeIntegrations = []
        #expect(state.integrationNews(now: Date()).isEmpty)
        state.activeIntegrations = [Integration.vercel.agentId]
        #expect(state.integrationNews(now: Date()).map(\.integration) == [.vercel])
    }
}
