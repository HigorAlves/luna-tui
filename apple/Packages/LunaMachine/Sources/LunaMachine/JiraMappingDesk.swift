import Foundation
import Observation

// MARK: - JiraMappingDesk
// `settings/jira` as a person edits it: shown at once, sent on the rev it was
// made on. One the machine moved under (409 `stale_rev`) is made again when
// what it changes is as it was; else, and on any failure, it waits here, shown,
// until the person sends it or takes the machine's. Nothing is sent by itself.

@MainActor
@Observable
public final class JiraMappingDesk {
    /// An edit that didn't go, and why.
    public struct Waiting: Equatable, Sendable {
        public let words: String
        /// What it changes was changed on the machine too.
        public let isConflict: Bool
    }

    /// The area as the machine last said it.
    public private(set) var area: MachineSettingsArea?
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    /// Why it couldn't be read.
    public private(set) var problem: String?
    public private(set) var waiting: Waiting?

    /// The person's edit, shown over the machine's; made on `base`.
    private var draft: JiraMapping?
    @ObservationIgnored private var base: JiraMapping?
    @ObservationIgnored private let client: () -> MachineClient
    @ObservationIgnored private var forgotten = 0

    public init(client: @escaping @MainActor () -> MachineClient) { self.client = client }

    /// What to draw.
    public var mapping: JiraMapping { draft ?? server }
    private var server: JiraMapping { JiraMapping(values: area?.values ?? [:]) }
    public var isRead: Bool { area != nil }

    public func forget() {
        guard isLoading || area != nil || draft != nil || problem != nil else { return }
        forgotten += 1
        area = nil
        draft = nil
        base = nil
        waiting = nil
        problem = nil
        isLoading = false
        isSaving = false
    }

    // MARK: Reading

    public func load() async {
        let asked = forgotten
        isLoading = true
        do {
            let read = try await client().settings(.jira)
            guard asked == forgotten else { return }
            adopt(read)
            problem = nil
        } catch {
            guard asked == forgotten else { return }
            problem = words(error)
        }
        isLoading = false
    }

    // MARK: Editing

    /// Shows an edit and sends it; while one is out, the next goes after it.
    public func edit(_ change: (JiraMapping) -> JiraMapping) async {
        guard area != nil else { return }
        let next = change(mapping)
        guard next != mapping else { return }
        if draft == nil { base = server }
        draft = next
        // One that waits is the person's to send: what they go on typing joins it.
        guard waiting == nil else { return }
        await save()
    }

    /// Sends what waits: once more as it was, or, on a conflict, over the machine's.
    public func sendWaiting() async {
        guard let was = waiting, !isSaving, let draft, let base else { return }
        waiting = nil
        if was.isConflict {
            self.draft = JiraMapping.over(draft, madeOn: base, server)
            self.base = server
        }
        await save()
    }

    /// The machine's stays; the person's edit is let go.
    public func takeTheirs() {
        guard !isSaving else { return }
        waiting = nil
        draft = nil
        base = nil
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        while let sending = draft, let area, let base {
            let asked = forgotten
            do {
                let answer = try await client().patch(.jira, MachineSettingsPatch(values: JiraMapping.patch(from: base, to: sending)), rev: area.rev)
                guard asked == forgotten else { return }
                landed(sending, answer)
            } catch let error as MachineError {
                guard asked == forgotten else { return }
                guard case .staleRev = error.refusal, let current = error.current(as: MachineSettingsArea.self) else {
                    waiting = Waiting(words: words(error), isConflict: false)
                    return
                }
                self.area = current
                guard let again = JiraMapping.rebase(draft ?? sending, madeOn: base, onto: server) else {
                    waiting = Waiting(words: words(error), isConflict: true)
                    return
                }
                // Nothing of it changed there: the same edit on what the machine has now.
                draft = again
                self.base = server
                if again == server { draft = nil }
            } catch {
                guard asked == forgotten else { return }
                waiting = Waiting(words: words(error), isConflict: false)
                return
            }
            guard draft != nil, draft != server else {
                draft = nil
                self.base = nil
                return
            }
        }
    }

    /// Taken: what was typed meanwhile goes on over the machine's answer.
    private func landed(_ sent: JiraMapping, _ answer: MachineSettingsArea) {
        area = answer
        problem = nil
        if let more = draft, more != sent {
            draft = JiraMapping.over(more, madeOn: sent, server)
            base = server
        } else {
            draft = nil
            base = nil
        }
    }

    /// The machine's word: an edit on its way stays on top.
    private func adopt(_ read: MachineSettingsArea) {
        if let had = area, read.rev < had.rev { return }
        area = read
    }

    private func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }
}
