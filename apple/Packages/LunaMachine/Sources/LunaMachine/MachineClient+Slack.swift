import Foundation

// Slack (contract: "Jira sites and Slack workspaces"; the bodies are hb-slack's, `SlackWire`). An item's id
// names its workspace, so a write goes there. No text of a message is ever logged (`MachineSlackDomain`).

extension MachineClient {
    public enum SlackPaths {
        public static let items = MachinePath("slack", "items")
        public static let refresh = MachinePath("slack", "refresh")
        public static func item(_ id: String) -> MachinePath { MachinePath("slack", "items", id) }
        public static func reply(_ id: String) -> MachinePath { item(id).appending("reply") }
        public static func task(_ id: String) -> MachinePath { item(id).appending("task") }
        public static func thread(_ id: String) -> MachinePath { item(id).appending("thread") }
        public static func undo(_ id: String) -> MachinePath { item(id).appending("undo") }
        public static func relation(_ id: String) -> MachinePath { item(id).appending("relation") }
        public static let watches = MachinePath("slack", "watches")
        public static func watch(_ id: String) -> MachinePath { MachinePath("slack", "watches", id) }
        /// `?since=7d|30d`.
        public static let metrics = MachinePath("slack", "metrics")
        public static let usergroups = MachinePath("slack", "usergroups")
        public static let channels = MachinePath("slack", "channels")
    }
}

extension MachineClient {
    public func slackItems() async throws -> MachineSlackSnapshot { try await send("GET", SlackPaths.items) }
    /// Reads Slack now, every workspace. The machine does only while the area is on.
    public func refreshSlack() async throws -> MachineSlackSnapshot { try await send("POST", SlackPaths.refresh, body: [String: String](), wait: Self.writeTimeout) }
    public func slackThread(_ id: String) async throws -> MachineSlackThread { try await send("GET", SlackPaths.thread(id)) }

    // MARK: An item

    public func slackDone(_ id: String, _ done: Bool) async throws -> MachineSlackItem { try await patchItem(id, ["done": .bool(done)]) }
    /// Nil wakes it.
    public func slackSnooze(_ id: String, until: Date?) async throws -> MachineSlackItem {
        try await patchItem(id, ["snoozedUntil": until.map { .string(MachineDate.text($0)) } ?? .null])
    }
    public func slackPriority(_ id: String, _ priority: MachineSlackPriority) async throws -> MachineSlackItem {
        try await patchItem(id, ["priority": .string(priority.rawValue)])
    }
    /// incident, bug, request, question, fyi, chatter or compliance_request.
    public func slackKind(_ id: String, _ kind: String) async throws -> MachineSlackItem { try await patchItem(id, ["kind": .string(kind)]) }

    private func patchItem(_ id: String, _ patch: WireValue) async throws -> MachineSlackItem {
        try await send("PATCH", SlackPaths.item(id), body: patch, wait: Self.writeTimeout)
    }

    /// Takes back the last Done or snooze; 409 `nothing_to_undo`.
    public func slackUndo(_ id: String) async throws -> MachineSlackItem {
        try await send("POST", SlackPaths.undo(id), body: [String: String](), wait: Self.writeTimeout)
    }

    /// Posts it as you, in the item's thread. `draft` is the one it was sent from, unchanged. The same key
    /// with the same words is the same reply: the machine posts it once.
    public func slackReply(_ id: String, text: String, nudge: Bool = false, draft: (id: String, hash: String)? = nil, key: String) async throws -> MachineSlackItem {
        var body: [String: WireValue] = ["text": .string(text), "nudge": .bool(nudge)]
        if let draft {
            body["draftId"] = .string(draft.id)
            body["draftHash"] = .string(draft.hash)
        }
        return try await send("POST", SlackPaths.reply(id), body: WireValue.object(body), .key(key), wait: Self.writeTimeout)
    }

    /// A ticket from it, in the machine's backlog; its id. 409 `already_task`.
    public func slackTask(_ id: String, title: String, repo: String? = nil, key: String) async throws -> String {
        struct Made: Decodable { let id: String }
        let body = ["title": title].merging(repo.map { ["repo": $0] } ?? [:]) { $1 }
        let made: Made = try await send("POST", SlackPaths.task(id), body: body, .key(key), accept: [201], wait: Self.writeTimeout)
        return made.id
    }

    /// What a thread is about. `target` is one of the item's candidates, or nil for a new one or none.
    public func slackRelation(_ id: String, _ relation: MachineSlackItem.Relation.Kind, target: String? = nil) async throws -> MachineSlackItem {
        let body = ["relation": relation.rawValue].merging(target.map { ["target": $0] } ?? [:]) { $1 }
        return try await send("POST", SlackPaths.relation(id), body: body, wait: Self.writeTimeout)
    }

    // MARK: Watches

    public func addSlackWatch(workspace: String, kind: MachineSlackWatch.Kind, value: String, label: String, priority: MachineSlackPriority?, key: String) async throws -> MachineSlackWatch {
        let body: WireValue = ["workspace": .string(workspace), "kind": .string(kind.rawValue), "value": .string(value), "label": .string(label),
                               "channels": [], "priority": priority.map { .string($0.rawValue) } ?? .null]
        return try await send("POST", SlackPaths.watches, body: body, .key(key), accept: [201], wait: Self.writeTimeout)
    }

    /// Only what is named changes; a floor of nil is none.
    public func patchSlackWatch(_ id: String, enabled: Bool? = nil, floor: MachineSlackPriority?? = nil) async throws -> MachineSlackWatch {
        var body: [String: WireValue] = [:]
        if let enabled { body["enabled"] = .bool(enabled) }
        if let floor { body["priority"] = floor.map { .string($0.rawValue) } ?? .null }
        return try await send("PATCH", SlackPaths.watch(id), body: WireValue.object(body), wait: Self.writeTimeout)
    }

    /// 409 `builtin` for a broadcast, which is only switched off.
    public func deleteSlackWatch(_ id: String) async throws { try await perform("DELETE", SlackPaths.watch(id), wait: Self.writeTimeout) }

    public func slackUsergroups(workspace: String) async throws -> [MachineSlackUsergroup] {
        try await send("GET", SlackPaths.usergroups, query: ["workspace": workspace])
    }
    public func slackChannels(workspace: String) async throws -> [MachineSlackChannel] {
        try await send("GET", SlackPaths.channels, query: ["workspace": workspace])
    }
}
