import Foundation
import LunaMachine

/// Which account a repository goes to on the machine, and by which rule.
struct MachineRepoPick: Equatable, Sendable {
    enum How: Equatable, Sendable { case picked, owner, only, notChosen, gone, noAccounts }
    let how: How
    /// The credential's id; nil when it goes to none.
    let account: String?

    nonisolated static func of(_ repo: String, in list: GitHubAccountList) -> MachineRepoPick {
        let key = "\(GitHubAccountList.host)/\(repo)".lowercased()
        switch list.route(repo) {
        case .account(let id): return .init(how: list.repos[key] != nil ? .picked : list.owners[(key as NSString).deletingLastPathComponent] != nil ? .owner : .only, account: id)
        case .notChosen: return .init(how: .notChosen, account: nil)
        case .gone: return .init(how: .gone, account: nil)
        case .noAccounts: return .init(how: .noAccounts, account: nil)
        }
    }

    /// Under a repository's account: how it came to be.
    var words: String? {
        switch how {
        case .picked, .noAccounts: nil
        case .owner: "Its owner's"
        case .only: "The only account"
        case .notChosen: "Several see it: choose one"
        case .gone: "The one chosen isn't connected: choose another"
        }
    }

    var asks: Bool { how == .notChosen || how == .gone }

    /// The repositories to list: those of the pull requests and those with a pick; each once, by name.
    nonisolated static func repositories(pulls: [String], list: GitHubAccountList?) -> [String] {
        let picked = (list?.repos.keys).map { $0.map { String($0.split(separator: "/", maxSplits: 1).last ?? "") } } ?? []
        var seen: Set<String> = [], out: [String] = []
        for repo in pulls + picked where repo.contains("/") && seen.insert(repo.lowercased()).inserted { out.append(repo) }
        return out.sorted { $0.lowercased() < $1.lowercased() }
    }

    /// The owners of these, and those with a default.
    nonisolated static func owners(_ repos: [String], list: GitHubAccountList?) -> [String] {
        let chosen = (list?.owners.keys).map { $0.compactMap { $0.split(separator: "/").last.map(String.init) } } ?? []
        var seen: Set<String> = []
        return (repos.compactMap { $0.split(separator: "/").first.map(String.init) } + chosen).filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.lowercased() < $1.lowercased() }
    }
}
