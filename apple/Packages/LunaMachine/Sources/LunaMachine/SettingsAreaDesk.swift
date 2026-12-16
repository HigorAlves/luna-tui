import Foundation
import Observation

// MARK: - SettingsAreaDesk
// One settings area as a form: read, edited here, sent from Save on the rev it
// was made on (a part of its values, each changed top-level key whole). A 409
// `stale_rev` adopts the machine's version and says so; the edit is let go.
// Nothing is sent by itself. `settings.changed` for the area reads it again.

@MainActor
@Observable
public final class SettingsAreaDesk {
    public let name: MachineSettingsArea.Name
    public private(set) var area: MachineSettingsArea?
    public private(set) var draft: [String: WireValue]?
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    /// Why it couldn't be read or saved, in the machine's words.
    public private(set) var problem: String?
    /// Said once after the machine's version was taken over an edit.
    public private(set) var notice: String?
    /// The area changed on the machine while an edit is open here: Save meets its new rev.
    public private(set) var changedThere = false

    @ObservationIgnored private let client: @MainActor () -> MachineClient
    @ObservationIgnored private var forgotten = 0

    public init(_ name: MachineSettingsArea.Name, client: @escaping @MainActor () -> MachineClient) {
        self.name = name
        self.client = client
    }

    /// What the form shows: the edit, over the machine's.
    public var shown: [String: WireValue] { draft ?? area?.values ?? [:] }
    public var isDirty: Bool { draft != nil && draft != area?.values }
    public var isRead: Bool { area != nil }

    public func load() async {
        let asked = forgotten
        isLoading = true
        defer { if asked == forgotten { isLoading = false } }
        do {
            let read = try await client().settings(name)
            guard asked == forgotten else { return }
            if let had = area, read.rev < had.rev { return }
            // An edit open: the machine's newer version isn't laid under it, or Save would write the old
            // value of every key you didn't touch back over it. Save meets the 409 and adopts.
            if isDirty, let had = area, read.rev > had.rev { changedThere = true; return }
            
            area = read
            problem = nil
        } catch {
            guard asked == forgotten else { return }
            problem = Self.words(error)
        }
    }

    public func edit(_ change: (inout [String: WireValue]) -> Void) {
        guard area != nil else { return }
        var next = shown
        change(&next)
        draft = next == area?.values ? nil : next
        notice = nil
    }

    public func discard() {
        draft = nil
        problem = nil
        changedThere = false
    }

    /// Sends the edit; true once the machine kept it.
    @discardableResult
    public func save() async -> Bool {
        guard let area, let draft, !isSaving else { return false }
        let patch = MergePatch.diff(from: area.values, to: draft, depth: 1)
        guard !patch.isEmpty else { self.draft = nil; return true }
        if let client = patch["client"], let why = ClientData.refusal(client, what: "Luna's board data") { problem = why; return false }
        let asked = forgotten
        isSaving = true
        defer { if asked == forgotten { isSaving = false } }
        do {
            let answer = try await client().patch(name, MachineSettingsPatch(values: patch), rev: area.rev)
            guard asked == forgotten else { return false }
            self.area = answer
            self.draft = nil
            changedThere = false
            problem = nil
            return true
        } catch let error as MachineError {
            guard asked == forgotten else { return false }
            if case .staleRev = error.refusal {
                if let current = error.current(as: MachineSettingsArea.self) { self.area = current } else { await load() }
                self.draft = nil
                changedThere = false
                notice = Self.adopted
                return false
            }
            problem = error.message
            return false
        } catch {
            guard asked == forgotten else { return false }
            problem = Self.words(error)
            return false
        }
    }

    /// The machine's word that the area changed: read again; an edit here stays until Save says.
    public func heard(_ change: MachineChange) {
        guard change.area == .settings, change.settingsArea == name.rawValue else { return }
        if let rev = change.rev, let area, rev <= area.rev { return }
        Task { await load() }
    }

    public func forget() {
        forgotten += 1
        area = nil
        draft = nil
        problem = nil
        notice = nil
        changedThere = false
        isLoading = false
        isSaving = false
    }

    nonisolated static let adopted = "These settings changed on the Harness meanwhile. Luna shows its version now; your change wasn't saved."

    nonisolated static func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }
}
