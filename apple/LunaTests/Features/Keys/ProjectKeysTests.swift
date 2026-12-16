import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Projects' keys, on the registry.
struct ProjectKeysTests {
    private static let list = [false, true].flatMap { a in [nil, "Off: the machine can't be reached"].map { ProjectListKeys.Facts(picked: a, hasRows: a, off: $0) } }
    private static let sheet = [false, true].flatMap { d in [nil, "Off: saving"].map { ProjectSheetKeys.Facts(off: $0, isDirty: d) } }

    @Test func theyPassTheAudit() {
        #expect(KeyAudit.problems(ProjectListKeys.self, facts: Self.list) == [])
        #expect(KeyAudit.problems(ProjectSheetKeys.self, facts: Self.sheet) == [])
    }

    @Test func whatTakesTheSettingsAwayAsksFirstAndWaitsForASave() {
        #expect(ProjectSheetKeys.bindings.filter { $0.risk == .destructive }.map(\.action) == [.importFile, .reset])
        #expect(ProjectListKeys.bindings.allSatisfy { $0.risk == .none })
        let dirty = ProjectSheetKeys.rows(ProjectSheetKeys.Facts(off: nil, isDirty: true))
        #expect(dirty.filter { $0.isOn }.count == 1, "only the tabs, while a change waits")
        let away = ProjectListKeys.rows(ProjectListKeys.Facts(picked: true, hasRows: true, off: "Off: the machine can't be reached"))
        #expect(away.first { $0.label == "add a project" }?.isOn == false)
    }
}
