import Foundation
import LunaCore
import LunaMachine
import Testing
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// The window, the Import sheet, the composer and Settings on the machine's Jira.
@MainActor
struct JiraMachineTests {
    private let machine = StubJiraMachine()
    private let acme = "acme.atlassian.net", home = "home.atlassian.net"

    private func issue(_ key: String, _ site: String, whole: Bool = false) -> JiraIssue {
        JiraIssue(key: key, url: "https://\(site)/browse/\(key)", summary: "\(key) words", description: whole ? "why\n\n- [x] one" : "", status: "To Do", site: site, isWhole: whole)
    }

    private func store(_ assigned: [JiraIssue], sites: [String]? = nil) -> JiraStore {
        let s = JiraStore()
        s.machine = machine
        s.take(JiraMachineReads(sites: (sites ?? [acme, home]).map { JiraSiteFacts(site: $0, account: JiraAccount(accountId: "A-\($0)", displayName: "Higor", email: nil, timeZone: "America/Sao_Paulo")) },
                                assigned: assigned, state: .connected, readAt: Date()))
        return s
    }
    private func window(_ s: JiraStore) -> JiraWindow { JiraWindow(jira: s, live: true, board: { Board() }) }

    // MARK: The window

    @Test func aKeyOnTwoSitesIsShownForBothAndOneIsPickedOnItsOwn() async {
        let w = window(store([issue("PLAT-1", acme), issue("PLAT-1", home), issue("PLAT-2", acme)]))
        w.show(key: "PLAT-2")
        #expect(w.selected == "\(acme)/PLAT-2")
        w.show(key: "\(home)/PLAT-1")
        #expect(w.selected == "\(home)/PLAT-1" && w.siteTag(of: issue("PLAT-1", home)) == "home")
        machine.found = [issue("PLAT-1", acme), issue("PLAT-1", home)]
        w.show(key: "PLAT-1")
        await eventually("searched") { w.view == .found }
        #expect(machine.asked.contains("search PLAT-1 *") && w.listed().rows.map(\.id) == ["\(acme)/PLAT-1", "\(home)/PLAT-1"])
        w.view = .assigned
        #expect(w.hits.isEmpty, "what was found goes with its view")
    }

    @Test func withOneSiteNothingIsTagged() {
        #expect(window(store([issue("PLAT-1", acme)], sites: [acme])).siteTag(of: issue("PLAT-1", acme)) == nil)
    }

    @Test func wordsAreSearchedForOnReturnAndNothingFoundIsSaid() async {
        let w = window(store([]))
        w.query = "login"
        w.submit()
        await eventually("asked") { w.lookFailure != nil }
        #expect(machine.asked == ["search login *"] && w.lookFailure == "No site has anything for “login”.")
    }

    @Test func theSiteShownNarrowsTheList() {
        let w = window(store([issue("PLAT-1", acme), issue("PLAT-1", home)]))
        w.site = home
        #expect(w.listed().order == ["\(home)/PLAT-1"])
    }

    @Test func theIssuePickedIsReadWholeAndEachSitesAccountIsItsOwn() async {
        let w = window(store([issue("PLAT-1", acme)]))
        machine.issues["\(acme)/PLAT-1"] = issue("PLAT-1", acme, whole: true)
        w.show(key: "PLAT-1")
        await w.loadDetail("\(acme)/PLAT-1")
        let row = w.listed().rows[0]
        #expect(w.issue(for: row).description.hasPrefix("why") && w.account(of: row.issue)?.accountId == "A-\(acme)")
    }

    @Test func offlineIsTheMachinesWord() {
        let w = window(store([]))
        #expect(w.offline == nil)
        machine.offline = "The Luna machine isn't running at 127.0.0.1:4318."
        #expect(w.offline == machine.offline)
    }

    /// There is no default site.
    @Test func aNewIssueNeedsASiteTheMappingNames() {
        let some = JiraWindowProject(key: "PLAT", name: "Platform", project: "app", site: acme), none = JiraWindowProject(key: "PLAT", name: "Platform", project: "app", site: nil)
        #expect(JiraNewIssueSheet.off(some, offline: nil) == nil)
        #expect(JiraNewIssueSheet.off(none, offline: nil) == "Off: PLAT has no site in Settings → Harness → Projects")
        #expect(JiraNewIssueSheet.off(some, offline: "It is down.") == "Off: it is down")
    }

    private func transition(_ fields: String = "") throws -> MachineJiraTransition {
        try JSONDecoder().decode(MachineJiraTransition.self, from: Data(#"{"id":"1","name":"Done","to":{"name":"Done","category":"done"},"hasScreen":true,"fields":[\#(fields)]}"#.utf8))
    }

    @Test func moveIsOffUntilWhatItAsksIsGiven() throws {
        let plain = try transition()
        let asks = try transition(#"{"id":"resolution","name":"Resolution","required":true,"hasDefault":false,"type":"resolution","allowed":[{"id":"1","name":"Fixed"}]}"#)
        let person = try transition(#"{"id":"p","name":"Approver","required":true,"hasDefault":false,"type":"user","allowed":null}"#)
        #expect(JiraMoveSheet.off(nil, values: [:], offline: nil) == "Off: pick where it goes" && JiraMoveSheet.off(plain, values: [:], offline: nil) == nil)
        #expect(JiraMoveSheet.off(asks, values: [:], offline: nil) == "Off: Resolution is needed" && JiraMoveSheet.off(asks, values: ["resolution": "Fixed"], offline: nil) == nil)
        #expect(JiraMoveSheet.off(person, values: [:], offline: nil)?.contains("Approver") == true && JiraMoveSheet.off(plain, values: [:], offline: "Down.") == "Off: down")
    }

    // MARK: Import

    private func model(_ issue: JiraIssue) -> JiraIssueImport {
        JiraIssueImport(issue: issue, project: UUID(uuidString: "6F1B7E10-0000-4000-8000-0000000000AA"), timeZone: nil, preference: .auto, accounts: AssistantAccounts(), apple: .available, ready: [])
    }

    /// A row of a list has no description: a ticket never gets an empty one for it.
    @Test func importReadsTheIssueWholeFirst() async {
        let w = window(store([issue("PLAT-1", acme)]))
        machine.issues["\(acme)/PLAT-1"] = issue("PLAT-1", acme, whole: true)
        await w.startImport(issue("PLAT-1", acme))
        #expect(w.importing?.description.hasPrefix("why") == true)
        let m = model(issue("PLAT-1", acme))
        await m.importToMachine(machine, triage: false)
        #expect(m.onMachine == nil && !machine.asked.contains { $0.hasPrefix("import") })
    }

    @Test func theSheetAsTheMachineTakesIt() {
        let m = model(issue("PLAT-1", acme, whole: true))
        m.draft.title = " Mine "
        m.draft.priority = .high
        m.draft.labels = ["notch"]
        m.draft.context = "from the comments"
        #expect(m.edit.title == "Mine" && m.edit.criteria == ["one"] && m.edit.manualPriority == .high && m.edit.labels == ["notch"])
        #expect(m.edit.projectId == "6f1b7e10-0000-4000-8000-0000000000aa" && m.edit.description.contains("## Context from Jira comments"))
    }

    @Test func importAndTriageMakesItOnceAndSendsWhatDidntGoAgain() async {
        let m = model(issue("PLAT-1", acme, whole: true)), ticket = UUID()
        machine.imported = .success(JiraImported(ticket: ticket, created: true, name: "LUNA-52", column: "Intake", problem: "the title changed"))
        await m.importToMachine(machine, triage: true)
        await m.importToMachine(machine, triage: true)
        #expect(machine.asked.filter { $0.hasPrefix("import") }.count == 1 && m.onMachine?.problem == "the title changed")
        machine.finished = JiraImported(ticket: ticket, created: true, name: "LUNA-52", column: "Triage", started: true)
        await m.finish(machine)
        #expect(machine.asked.last == "finish start" && JiraImportWords.done(m.onMachine!, key: "PLAT-1") == "LUNA-52 is in Triage, started, linked to PLAT-1.")
    }

    /// A retry has the first one's name; sent again after a look, another.
    @Test func aRetryIsTheSameRequestUntilThePersonSendsItAgain() async {
        let m = model(issue("PLAT-1", acme, whole: true))
        machine.imported = .failure(MachineError.noAnswer)
        await m.importToMachine(machine, triage: false)
        machine.imported = .failure(MachineError.api(status: 409, code: "idempotency_pending", message: "it may have been sent"))
        await m.importToMachine(machine, triage: false)
        #expect(machine.keys.count == 2 && machine.keys[0] == machine.keys[1] && m.mayHaveGone && m.importFailure == "it may have been sent")
        await m.importAgain(machine)
        #expect(machine.keys[2] != machine.keys[0])
        #expect(JiraImportWords.done(JiraImported(ticket: UUID(), created: false), key: "PLAT-1") == "PLAT-1 is already on the board; that ticket is as it was.")
    }

    // MARK: The composer

    @Test func aMentionIsReadWholeThroughTheMachine() async {
        let s = store([issue("PLAT-1", acme)])
        machine.issues["\(acme)/PLAT-1"] = issue("PLAT-1", acme, whole: true)
        let body = await MentionSources.machineBody("\(acme)/PLAT-1", ref: .jira("\(acme)/PLAT-1"), store: s, tokens: 2000)
        #expect(body.contains("why") && machine.asked == ["issue \(acme)/PLAT-1"])
    }

    @Test func aKeyAloneOnSeveralSitesIsNeverGuessed() async {
        let s = store([])
        machine.found = [issue("PLAT-1", acme), issue("PLAT-1", home)]
        let both = await MentionSources.machineBody("PLAT-1", ref: .jira("PLAT-1"), store: s, tokens: 2000)
        #expect(both == "Jira issue PLAT-1: Luna couldn't read it (it is on several sites: \(acme), \(home)).")
        machine.found = [issue("PLAT-1", home)]
        machine.issues["\(home)/PLAT-1"] = issue("PLAT-1", home, whole: true)
        #expect(await MentionSources.machineBody("PLAT-1", ref: .jira("PLAT-1"), store: s, tokens: 2000).contains("why"))
        #expect(store([issue("PLAT-1", acme), issue("PLAT-1", home)]).issue("PLAT-1") == nil)
    }

    // MARK: Settings

    /// Nothing on the machine is the Keychain's, and nothing is called encrypted.
    @Test func thePrivacyWordsAreTheMachines() {
        for words in [MachineJiraSettings.privacy] {
            #expect(!words.localizedCaseInsensitiveContains("keychain") && !words.localizedCaseInsensitiveContains("encrypt") && !words.contains("Approved"))
        }
    }

    // MARK: Credentials

    @Test func aTypedSitesTokenSaysItsEndAndItsCloud() {
        #expect(MachineCredentialSecret.typed(.jira, ["site": "a", "email": "e", "token": "t"]) == .jira(site: "a", email: "e", token: "t"))
        #expect(MachineCredentialSecret.typed(.jira, ["site": "a", "email": "e", "token": "t", "expiresAt": "2027-01-31", "cloudId": "c-1"]) == .jira(site: "a", email: "e", token: "t", expiresAt: "2027-01-31", cloudId: "c-1"))
        #expect(MachineCredentialSecret.typed(.jira, ["site": "a", "email": "e", "token": "t", "expiresAt": "next year"]) == nil)
    }
}
