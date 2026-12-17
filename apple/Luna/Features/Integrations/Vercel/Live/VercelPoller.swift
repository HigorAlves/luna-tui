import Foundation
import LunaNetworking
import LunaCore

/// Vercel deployments.
///
/// Only finished deployments are kept; the newest one makes a sound when it
/// finishes, if Luna follows Vercel. Home's Up next shows it.
enum VercelSource: IntegrationSource {
    typealias Payload = [VercelDeployment]

    static let integration = Integration.vercel
    static let startDelay: TimeInterval = 5
    static let interval: TimeInterval = 30

    /// No credential while `integrations.vercel` is off (Labs): nothing is polled.
    static func credential() async -> String? {
        guard await MainActor.run(body: { FeatureFlags.shared.isOn(.integrationsVercel) }) else { return nil }
        return integration.keychainKey.flatMap { KeychainStore.shared.get($0) }
    }

    /// `integrations.vercel` switched in Labs: off forgets what was read and
    /// stops polling; on reads at once. Never in the test host.
    @MainActor static func followFlag(flags: FeatureFlags = .shared, state: IslandState = .shared) {
        flags.onChange(of: .integrationsVercel) { on in
            if !on {
                state.vercelDeployments = []
                state.vercelLoaded = false
                state.vercelError = nil
            }
            Task { await VercelPoller.shared.configurationChanged() }
        }
    }

    /// A deployment is only announced once. Was an instance var on the old class.
    /// The latest deployment last seen, and its state.
    @MainActor private static var lastSeen: (id: String, state: String)?

    private static let terminalStates = ["READY", "ERROR", "CANCELED"]

    static func load(token: String, fetch: IntegrationFetch) async throws -> [VercelDeployment]? {
        guard let request = request(token: token) else { return nil }
        return deployments(from: try await fetch.json(request))
    }

    static func request(token: String) -> URLRequest? {
        guard let url = URL(string: "https://api.vercel.com/v6/deployments?limit=5") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        request.addValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    /// The finished deployments, newest first. Nil when none has finished, so
    /// a poll that lands mid-build leaves the last list on screen.
    static func deployments(from data: Data) -> [VercelDeployment]? {
        guard let list = WireJSON.decode(List.self, from: data) else { return nil }
        let finished = list.deployments.elements
            .filter { terminalStates.contains($0.state) }
            .map(\.deployment)
        return finished.isEmpty ? nil : finished
    }

    /// `GET /v6/deployments`, as much of it as Luna reads.
    struct List: Decodable {
        let deployments: Rows<Row>
    }

    struct Row: Decodable {
        let uid: String
        let name: String
        let state: String
        let url: String?
        /// Milliseconds since 1970.
        let createdAt: Double?
        let meta: Commit?

        var deployment: VercelDeployment {
            VercelDeployment(id: uid, projectName: name, url: url ?? "", state: state,
                             createdAt: Date(timeIntervalSince1970: (createdAt ?? 0) / 1000),
                             commitMessage: meta?.message, branch: meta?.branch)
        }
    }

    /// The commit a deployment was built from. Vercel names the keys after the
    /// git host the project is linked to.
    struct Commit: Decodable {
        let githubCommitMessage: String?, githubCommitRef: String?
        let gitlabCommitMessage: String?, gitlabCommitRef: String?
        let bitbucketCommitMessage: String?, bitbucketBranch: String?

        var message: String? { githubCommitMessage ?? gitlabCommitMessage ?? bitbucketCommitMessage }
        var branch: String? { githubCommitRef ?? gitlabCommitRef ?? bitbucketBranch }
    }

    @MainActor static func apply(_ deployments: [VercelDeployment]) {
        apply(deployments, flags: .shared, state: .shared, sounds: .shared)
    }

    @MainActor static func apply(_ deployments: [VercelDeployment], flags: FeatureFlags, state: IslandState,
                                 sounds: SoundEngine) {
        // A poll that left before the flag went off lands nowhere.
        guard flags.isOn(.integrationsVercel) else { return }
        commit(deployments, to: \.vercelDeployments, in: state)
        commit(true, to: \.vercelLoaded, in: state)

        // Only the projects the user picked (all of them when none is picked)
        // can make a sound, and only while Luna follows Vercel.
        let picked = state.vercelProjectFilter
        guard let newest = deployments.first(where: { picked.isEmpty || picked.contains($0.projectName) })
        else { return }
        let sound = Self.sound(previous: lastSeen, latest: (newest.id, newest.state))
        lastSeen = (newest.id, newest.state)
        if let sound, state.activeIntegrations.contains(Integration.vercel.agentId) {
            sounds.play(sound)
        }
    }

    /// The account's project names, sorted, for Settings' project filter.
    /// Empty when they cannot be read; Settings says so.
    static func projectNames(token: String) async -> [String] {
        guard let url = URL(string: "https://api.vercel.com/v9/projects?limit=100") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.addValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        guard let (body, _) = try? await IntegrationFetch.transport.send(request) else { return [] }
        return projectNames(from: body)
    }

    static func projectNames(from data: Data) -> [String] {
        struct Projects: Decodable {
            let projects: Rows<Project>
            struct Project: Decodable { let name: String }
        }
        return (WireJSON.decode(Projects.self, from: data)?.projects.elements.map(\.name) ?? []).sorted()
    }

    /// The sound for the latest deployment: when it finishes (or a new one
    /// arrives finished), once. First sight is silent, and so is a cancel.
    static func sound(previous: (id: String, state: String)?, latest: (id: String, state: String)) -> String? {
        guard let previous else { return nil }
        if previous.id == latest.id && previous.state == latest.state { return nil }
        switch IntegrationFeed.vercelStatus(latest.state) {
        case .ok: return "finish"
        case .failed: return "error"
        case .working, .quiet: return nil
        }
    }

    /// The card says why it has nothing, instead of loading forever.
    @MainActor static func report(_ error: String?) { commit(error, to: \.vercelError) }
}

enum VercelPoller {
    static let shared = IntegrationDriver<VercelSource>()
}
