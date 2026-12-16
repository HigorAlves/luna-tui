import Foundation

// MARK: - GitHubSettingsValues
// `settings/github`'s values, typed: the review bots (`trustedBots`) whose comments the Harness handles like a
// collaborator's, and whose approval settles a fix the Harness pushed. The Harness keeps each as its login, in lower
// case with `[bot]`; a key Luna doesn't know stays as it is.

public struct GitHubSettingsValues: Equatable, Sendable {
    public var values: [String: WireValue]
    public init(values: [String: WireValue]) { self.values = values }

    public var trustedBots: [String] {
        get { if case .array(let list)? = values["trustedBots"] { list.compactMap(\.string) } else { [] } }
        set { values["trustedBots"] = .array(newValue.map { .string($0) }) }
    }

    /// Adds a bot by the name typed, trimmed, once whatever its case or a `[bot]` left out.
    public mutating func add(_ typed: String) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let key = { (s: String) in s.lowercased().replacingOccurrences(of: "[bot]", with: "") }
        guard !trustedBots.contains(where: { key($0) == key(name) }) else { return }
        trustedBots.append(name)
    }
}
