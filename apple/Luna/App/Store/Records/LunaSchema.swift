import SwiftData

/// Every model Luna keeps, as one versioned schema. Versioned from the first
/// day so a later change is a planned migration; with CloudKit behind it a
/// change may only add (see CLAUDE.md).
enum LunaSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [FocusSessionRecord.self] }
}

/// Write with Luna's coach: the fixes taken and the day's writing, added.
enum LunaSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [FocusSessionRecord.self, WritingPatternRecord.self, WritingActivityRecord.self]
    }
}

/// Snapping's desks: a saved arrangement and its windows, added.
enum LunaSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [FocusSessionRecord.self, WritingPatternRecord.self, WritingActivityRecord.self,
         DeskRecord.self, DeskWindowRecord.self]
    }
}

/// The board: a record per task and one for the rest, added.
enum LunaSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [FocusSessionRecord.self, WritingPatternRecord.self, WritingActivityRecord.self,
         DeskRecord.self, DeskWindowRecord.self, BoardTaskRecord.self, BoardStateRecord.self]
    }
}

/// Saved chats: a record per session Luna ran, added.
enum LunaSchemaV5: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(5, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [FocusSessionRecord.self, WritingPatternRecord.self, WritingActivityRecord.self,
         DeskRecord.self, DeskWindowRecord.self, BoardTaskRecord.self, BoardStateRecord.self, AgentSessionRecord.self]
    }
}

/// The schema the store opens with.
typealias LunaSchemaCurrent = LunaSchemaV5

enum LunaMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LunaSchemaV1.self, LunaSchemaV2.self, LunaSchemaV3.self, LunaSchemaV4.self, LunaSchemaV5.self] }
    /// Each version only adds models, nothing changed: SwiftData migrates them alone.
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: LunaSchemaV1.self, toVersion: LunaSchemaV2.self),
         .lightweight(fromVersion: LunaSchemaV2.self, toVersion: LunaSchemaV3.self),
         .lightweight(fromVersion: LunaSchemaV3.self, toVersion: LunaSchemaV4.self),
         .lightweight(fromVersion: LunaSchemaV4.self, toVersion: LunaSchemaV5.self)]
    }
}
