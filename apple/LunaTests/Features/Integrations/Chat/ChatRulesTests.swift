import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Teams' rules: VIPs (matched by Teams' id or email), the always-P0 words and the reply clocks.
@MainActor
struct ChatRulesTests {
    /// A stored value an earlier build wrote (a VIP with a Slack id) still reads; the Slack id is no longer kept, so a
    /// write puts the rest back as it was.
    @Test func aStoredValueWithASlackIdStillReads() throws {
        let suite = "chat-rules-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ChatRulesStore.key == "chatRules")
        let stored = #"{"vips":[{"name":"Mika Kato","email":"mika@acme.com","slackId":"UMIKA"},{"name":"Carla Borges","email":"carla@acme.com","teamsId":"AAD-CARLA"}],"alwaysP0":["crash","outage"],"replyWithin":{"P0":10,"P1":30,"P3":240}}"#
        defaults.set(Data(stored.utf8), forKey: "chatRules")

        let store = ChatRulesStore(defaults: defaults)
        #expect(store.rules.vips == [ChatPerson(name: "Mika Kato", email: "mika@acme.com"),
                                     ChatPerson(name: "Carla Borges", email: "carla@acme.com", teamsId: "AAD-CARLA")])
        #expect(store.rules.alwaysP0 == ["crash", "outage"])
        #expect(store.rules.replyWithin == [.p0: 10, .p1: 30, .p3: 240])
        store.edit { $0.alwaysP0.append("security") }
        let data = try #require(defaults.data(forKey: "chatRules"))
        let written = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        #expect(written["alwaysP0"] as? [String] == ["crash", "outage", "security"] && written["replyWithin"] != nil)
    }

    @Test func teamsStartsFromTheStoresRulesAndItsEditsAreTheStores() {
        let store = ChatRulesStore(defaults: nil)
        store.edit { $0.vips = [ChatPerson(name: "Mika Kato", email: "mika@acme.com")] }
        let teams = TeamsInbox(defaults: nil, live: false, transport: GraphWire().transport, rules: store)
        #expect(teams.settings.rules.vips == [ChatPerson(name: "Mika Kato", email: "mika@acme.com")])

        teams.editSettings {
            $0.rules.alwaysP0 = ["security"]
            $0.rules.replyWithin[.p0] = 15
        }
        #expect(store.rules.alwaysP0 == ["security"] && store.rules.replyWithin[.p0] == 15)
    }

    @Test func peopleAreMatchedByTeamsIdOrEmail() {
        var rules = ChatRules()
        rules.vips = [ChatPerson(name: "Mika Kato", email: "Mika@Acme.com"),
                      ChatPerson(name: "João Rocha"),
                      ChatPerson(name: "Carla Borges", email: "carla@acme.com", teamsId: "AAD-CARLA")]
        var t = TeamsSettings()
        t.rules = rules
        #expect(TeamsItems.isVip(TeamsAuthor(id: "AAD-MIKA", name: "Mika", isApp: false, email: "mika@acme.com"), rules: rules), "by email")
        #expect(!TeamsItems.isVip(TeamsAuthor(id: "AAD-JOAO", name: "João", isApp: false, email: "joao@acme.com"), rules: rules), "no email, no Teams id: nobody")
        #expect(TeamsItems.isVip(TeamsAuthor(id: "AAD-CARLA", name: "Carla", isApp: false), rules: rules), "by Teams' own id")

        #expect(ChatPerson(name: "x").inTeams == false && ChatPerson(name: "x", email: "a@b.c").inTeams)

        // An email Teams gives later reaches a VIP picked without one.
        rules.vips.append(ChatPerson(name: "Ana Dias", teamsId: "AAD-ANA"))
        let learned = rules.learnEmail(teamsId: "AAD-ANA", email: "ana@acme.com")
        #expect(learned)
        #expect(TeamsItems.isVip(TeamsAuthor(id: "AAD-OTHER", name: "Ana", isApp: false, email: "ana@acme.com"), rules: rules))
    }
}
